// SPDX-License-Identifier: GPL-2.0
/*
 * OMEN 45L GT22-2xxx desktop fan telemetry and bounded airflow presets.
 * The desktop GM2C/GM2D queries follow Xedecimal/omen-led-lcd's
 * omen_fan_hwmon. GM32 is the desktop duty request used by OMEN Gaming Hub.
 * Verified against the 8A96 F.34 ACPI tables and live tachometers.
 */
#include <linux/acpi.h>
#include <linux/dmi.h>
#include <linux/hwmon.h>
#include <linux/jiffies.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/platform_device.h>
#include <linux/unaligned.h>
#include <linux/wmi.h>

#define HP_BIOS "5FB7F034-2C63-45E9-BE91-3D44E2C707E4"
#define CHANNELS 7
#define KEEP 0xff

static struct platform_device *pdev;
static DEFINE_MUTEX(omen_lock);
static u8 levels[CHANNELS];
static unsigned long expires;
static bool valid;

static const char *const labels[] = {
	"Exhaust 1", "Pump 2", "Exhaust 3", "CPU 4",
	"Intake 5", "Intake 6", "Intake 7"
};

/* Method 1 is a write, method 3 returns 128 bytes after an 8-byte header. */
static int omen_command(u32 op, const u8 *duty, u8 *data)
{
	struct {
		u32 signature, command, query, length;
		u8 payload[128];
	} args = {
		.signature = 0x55434553, .command = 0x20008, .query = op,
		.length = duty ? 128 : 4
	};
	struct acpi_buffer in = { sizeof(args), &args };
	struct acpi_buffer out = { ACPI_ALLOCATE_BUFFER, NULL };
	union acpi_object *result;
	int ret = -EIO;

	if (duty)
		memcpy(args.payload, duty, CHANNELS);
	if (ACPI_FAILURE(wmi_evaluate_method(HP_BIOS, 0, duty ? 1 : 3, &in, &out)))
		goto done;
	result = out.pointer;
	if (!result || result->type != ACPI_TYPE_BUFFER ||
	    !result->buffer.pointer || result->buffer.length < (duty ? 8 : 136) ||
	    get_unaligned_le32(result->buffer.pointer + 4))
		goto done;
	if (!duty)
		memcpy(data, result->buffer.pointer + 8, 128);
	ret = 0;
done:
	kfree(out.pointer);
	return ret;
}

/* This board's WMI handler sleeps for 200 ms. Share one sample across channels. */
static int refresh(void)
{
	u8 data[128];
	int ret;

	if (valid && time_before(jiffies, expires))
		return 0;
	ret = omen_command(0x2d, NULL, data);
	if (ret)
		return ret;
	memcpy(levels, data, CHANNELS);
	expires = jiffies + HZ;
	valid = true;
	return 0;
}

static umode_t visible(const void *drvdata, enum hwmon_sensor_types type,
		       u32 attr, int channel)
{
	return type == hwmon_fan && (attr == hwmon_fan_input ||
				     attr == hwmon_fan_label) ? 0444 : 0;
}

static int read_fan(struct device *dev, enum hwmon_sensor_types type, u32 attr,
		    int channel, long *value)
{
	int ret;

	if (type != hwmon_fan || attr != hwmon_fan_input || channel < 0 ||
	    channel >= CHANNELS)
		return -EOPNOTSUPP;
	mutex_lock(&omen_lock);
	ret = refresh();
	if (!ret)
		*value = levels[channel] * 100L;
	mutex_unlock(&omen_lock);
	return ret;
}

static int read_label(struct device *dev, enum hwmon_sensor_types type, u32 attr,
		      int channel, const char **label)
{
	if (type != hwmon_fan || attr != hwmon_fan_label || channel < 0 ||
	    channel >= CHANNELS)
		return -EOPNOTSUPP;
	*label = labels[channel];
	return 0;
}

static const struct hwmon_ops ops = {
	.is_visible = visible, .read = read_fan, .read_string = read_label,
};
#define FAN (HWMON_F_INPUT | HWMON_F_LABEL)
static const struct hwmon_channel_info *const channels[] = {
	HWMON_CHANNEL_INFO(fan, FAN, FAN, FAN, FAN, FAN, FAN, FAN), NULL
};
static const struct hwmon_chip_info chip = { .ops = &ops, .info = channels };

/* Never write to the pump or the unpopulated third channel. No raw WMI,
 * arbitrary duty or fan-stop interface is exposed to userspace.
 */
static ssize_t airflow_store(struct device *dev, struct device_attribute *attr,
			     const char *buf, size_t count)
{
	static const u8 quiet[] = { 27, KEEP, KEEP, 24, 27, 27, 27 };
	static const u8 medium[] = { 33, KEEP, KEEP, 31, 33, 33, 33 };
	static const u8 base[] = { 40, KEEP, KEEP, 38, 40, 40, 40 };
	static const u8 balanced[] = { 46, KEEP, KEEP, 44, 46, 46, 46 };
	static const u8 load[] = { 55, KEEP, KEEP, 53, 56, 56, 56 };
	static const u8 hot[] = { 60, KEEP, KEEP, 60, 65, 65, 65 };
	const u8 *preset;
	int ret;

	if (sysfs_streq(buf, "quiet"))
		preset = quiet;
	else if (sysfs_streq(buf, "medium"))
		preset = medium;
	else if (sysfs_streq(buf, "base"))
		preset = base;
	else if (sysfs_streq(buf, "balanced"))
		preset = balanced;
	else if (sysfs_streq(buf, "load"))
		preset = load;
	else if (sysfs_streq(buf, "hot"))
		preset = hot;
	else
		return -EINVAL;

	mutex_lock(&omen_lock);
	ret = omen_command(0x32, preset, NULL);
	mutex_unlock(&omen_lock);
	if (ret)
		return ret;
	return count;
}
static DEVICE_ATTR_WO(airflow);
static struct attribute *omen_attrs[] = { &dev_attr_airflow.attr, NULL };
ATTRIBUTE_GROUPS(omen);

static int __init omen_init(void)
{
	/* Two fan types per byte, low nibble first. */
	static const u8 layout[] = { 0x43, 0x13, 0x55, 0x05 };
	struct device *hwmon;
	u8 data[128];
	int ret;

	if (!dmi_match(DMI_BOARD_NAME, "8A96") ||
	    !dmi_match(DMI_BIOS_VERSION, "F.34") || !wmi_has_guid(HP_BIOS))
		return -ENODEV;
	/* Respect firmware-only control and reject a different channel map. */
	if (omen_command(0x28, NULL, data) || (data[4] & BIT(3)) ||
	    omen_command(0x2c, NULL, data) || memcmp(data, layout, sizeof(layout)))
		return -ENODEV;
	ret = refresh();
	if (ret)
		return ret;
	pdev = platform_device_register_simple("omen-case-fans", -1, NULL, 0);
	if (IS_ERR(pdev))
		return PTR_ERR(pdev);
	hwmon = devm_hwmon_device_register_with_info(&pdev->dev, "omen_case",
						     NULL, &chip, omen_groups);
	if (IS_ERR(hwmon)) {
		platform_device_unregister(pdev);
		return PTR_ERR(hwmon);
	}
	return 0;
}

static void __exit omen_exit(void)
{
	platform_device_unregister(pdev);
}
module_init(omen_init);
module_exit(omen_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("HP OMEN 8A96 F.34 desktop fan RPM and airflow presets");

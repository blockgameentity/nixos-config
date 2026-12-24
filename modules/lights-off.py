"""Turn off case, motherboard and RAM lighting. Packets as in OpenRGB."""

import ctypes
import fcntl
import glob
import os
import select
import time


def find(vid, pid):
    want = f"{vid:08X}:{pid:08X}"
    for node in sorted(glob.glob("/sys/class/hidraw/*")):
        with open(node + "/device/uevent") as f:
            if want in f.read().upper():
                yield "/dev/" + os.path.basename(node)


def omen(fd):
    """HP OMEN 45L: logo, light bar, CPU cooler and case fans."""
    for power in (1, 2):  # powered on, suspended
        for zone in range(1, 8):
            packet = bytearray(58)
            packet[0x02] = 0x12
            packet[0x03] = 0x05  # off
            packet[0x36] = zone
            packet[0x37] = power
            os.write(fd, packet)
            time.sleep(0.05)


def aura(fd):
    """ASUS motherboard: onboard LEDs, RGB and addressable headers."""

    def send(*data):
        os.write(fd, bytes([0xEC, *data]).ljust(65, b"\0"))
        time.sleep(0.02)

    send(0xB0)  # configuration table
    reply = os.read(fd, 65) if select.select([fd], [], [], 2)[0] else b""
    if len(reply) < 64 or reply[1] != 0x30:
        raise RuntimeError(f"unexpected Aura reply: {reply.hex()}")
    table = reply[4:]
    leds = table[0x1B]
    channels = table[0x02] + (1 if leds else 0)
    send(0x52, 0x53, 0x00, 0x01)
    for shutdown in (0, 1):  # running, powered off
        for channel in range(channels):
            send(0x35, channel, 0, shutdown, 0)  # effect 0: off
        mask = (1 << leds) - 1
        send(0x36, mask >> 8, mask & 0xFF, shutdown)  # all black
    send(0x3F, 0x55)  # save in the controller


class SmbusData(ctypes.Union):
    _fields_ = [
        ("byte", ctypes.c_uint8),
        ("word", ctypes.c_uint16),
        ("block", ctypes.c_uint8 * 34),
    ]


class SmbusCall(ctypes.Structure):
    _fields_ = [
        ("read", ctypes.c_uint8),
        ("register", ctypes.c_uint8),
        ("size", ctypes.c_uint32),
        ("data", ctypes.POINTER(SmbusData)),
    ]


def fury(fd, address):
    """Kingston FURY DDR5 module. Written only if it identifies itself."""

    def transfer(read, register, size, data):
        for attempt in range(5):
            try:
                fcntl.ioctl(fd, 0x0720, SmbusCall(read, register, size, data))
                return
            except OSError:
                if attempt == 4:
                    raise
                time.sleep(0.03 * (attempt + 1))

    def write(register, value):
        transfer(0, register, 2, ctypes.pointer(SmbusData(byte=value)))

    def read(register):
        data = SmbusData()
        transfer(1, register, 3, ctypes.pointer(data))
        return data.word >> 8

    fcntl.ioctl(fd, 0x0703, address)
    write(0x08, 0x53)  # begin
    time.sleep(0.02)
    try:
        if bytes(read(i) for i in range(1, 5)) != b"FURY":
            raise RuntimeError(f"no FURY signature at {address:#x}")
        write(0x09, 0x10)  # direct mode
        write(0x20, 0)  # brightness
        for register in range(0x50, 0x50 + 3 * 12):
            write(register, 0)
        time.sleep(0.02)
        if read(0x09) != 0x10 or read(0x20) != 0:
            raise RuntimeError(f"RAM lighting at {address:#x} did not turn off")
    finally:
        write(0x08, 0x44)  # apply
        time.sleep(0.02)


found = False
for name, ids, off in (
    ("HP OMEN", (0x103C, 0x84FD), omen),
    ("ASUS Aura", (0x0B05, 0x1939), aura),
):
    for path in find(*ids):
        fd = os.open(path, os.O_RDWR)
        try:
            off(fd)
        finally:
            os.close(fd)
        print(f"{name} ({path}): lights off")
        found = True
if any(find(0x103C, 0x84FD)):  # the desktop's two DIMMs
    buses = [
        os.path.basename(os.path.dirname(path))
        for path in glob.glob("/sys/class/i2c-dev/*/name")
        if open(path).read().startswith("SMBus I801")
    ]
    if not buses:
        raise SystemExit("SMBus not ready")
    fd = os.open("/dev/" + buses[0], os.O_RDWR)
    for address in (0x61, 0x63):
        fury(fd, address)
        print(f"Kingston FURY RAM ({address:#x}): lights off")
    os.close(fd)
if not found:
    raise SystemExit("no known lighting controller found")

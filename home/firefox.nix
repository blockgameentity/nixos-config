# Firefox, declared: enterprise policies on top of the existing profile (the
# Renai skin and its preferences are home/gui-theme.nix). Policies never touch
# the profile's data (tabs, history, logins, cookies); they set what Firefox
# does and which extensions it keeps installed. about:policies lists them.
#
# Extensions come from addons.mozilla.org and stay installed (they update
# themselves). Bitwarden needs its server set once, in the extension:
# Settings, Self-hosted, https://vault.desu.re (modules/vaultwarden.nix).
_:
let
  amo = slug: "https://addons.mozilla.org/firefox/downloads/latest/${slug}/latest.xpi";
  keep = slug: {
    installation_mode = "force_installed";
    install_url = amo slug;
  };
in
{
  programs.firefox.policies = {
    ExtensionSettings = {
      "uBlock0@raymondhill.net" = keep "ublock-origin";
      "{446900e4-71c2-419f-a6a7-df9c091e268b}" = keep "bitwarden-password-manager";
    };

    # Nothing phones home, nothing advertises.
    DisableTelemetry = true;
    DisableFirefoxStudies = true;
    DisablePocket = true;
    DontCheckDefaultBrowser = true;
    NoDefaultBookmarks = true;
    FirefoxHome = {
      Search = true;
      TopSites = true;
      SponsoredTopSites = false;
      Highlights = false;
      Pocket = false;
      SponsoredPocket = false;
      Snippets = false;
      Locked = false;
    };
    FirefoxSuggest = {
      WebSuggestions = false;
      SponsoredSuggestions = false;
      ImproveSuggest = false;
      Locked = false;
    };
    UserMessaging = {
      ExtensionRecommendations = false;
      FeatureRecommendations = false;
      UrlbarInterventions = false;
      SkipOnboarding = true;
      MoreFromMozilla = false;
      FirefoxLabs = false;
      Locked = false;
    };

    # Passwords live in Bitwarden (vault.desu.re), not in Firefox.
    PasswordManagerEnabled = false;
    OfferToSaveLogins = false;
    AutofillCreditCardEnabled = false;

    EnableTrackingProtection = {
      Value = true;
      Cryptomining = true;
      Fingerprinting = true;
      EmailTracking = true;
      Locked = false;
    };
    # The system resolver, so tailnet names (*.ts.net, MagicDNS) resolve.
    DNSOverHTTPS = {
      Enabled = false;
      Locked = false;
    };
    HardwareAcceleration = true;
    PictureInPicture.Enabled = true;
  };
}

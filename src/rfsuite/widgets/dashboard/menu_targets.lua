-- Generated from app/manifest.lua by bin/dashboard/make_menu_list.lua. Do not edit: mark the page's entry
-- `quickMenu` in the manifest and run that script.
return {
  areas = {
    { id = "flight_tuning", title = "@i18n(app.modules.flight_tuning.name)@" },
    { id = "setup", title = "@i18n(app.modules.setup.name)@" },
    { id = "tools", title = "@i18n(app.modules.tools.name)@" },
    { id = "settings", title = "@i18n(app.modules.settings.name)@" },
  },
  pages = {
    { id = "flight_tuning_pids_page", title = "@i18n(app.modules.pids.name)@", menuId = "flight_tuning_pids_page", icon = "flight_tuning_pids_icon", area = "flight_tuning", enabledWhen = "fblConnected" },
    { id = "flight_tuning_rates_page", title = "@i18n(app.modules.rates.name)@", menuId = "flight_tuning_rates_page", icon = "flight_tuning_rates_icon", area = "flight_tuning", enabledWhen = "fblConnected" },
    { id = "flight_tuning_tune_advisor_page", title = "@i18n(app.modules.tune_advisor.name)@", menuId = "flight_tuning_tune_advisor_page", icon = "flight_tuning_tune_advisor_icon", area = "flight_tuning", enabledWhen = "fblConnected", minApiVersion = { 12, 0, 10 } },
    { id = "flight_tuning_governor_page", title = "@i18n(app.modules.governor.name)@", menuId = "flight_tuning_governor_page", icon = "flight_tuning_governor_icon", area = "flight_tuning", group = "@i18n(app.modules.flight_tuning.name)@", enabledWhen = "fblConnected", minApiVersion = { 12, 0, 9 } },
    { id = "flight_tuning_advanced_filters_page", title = "@i18n(app.modules.filters.name)@", menuId = "flight_tuning_advanced_filters_page", icon = "flight_tuning_advanced_filters_icon", area = "flight_tuning", group = "@i18n(app.modules.advanced.name)@", enabledWhen = "fblConnected" },
    { id = "flight_tuning_advanced_rescue_page", title = "@i18n(app.modules.rescue.name)@", menuId = "flight_tuning_advanced_rescue_page", icon = "flight_tuning_advanced_rescue_icon", area = "flight_tuning", group = "@i18n(app.modules.advanced.name)@", enabledWhen = "fblConnected" },
    { id = "setup_telemetry_page", title = "@i18n(app.modules.telemetry.name)@", menuId = "setup_telemetry_page", icon = "setup_telemetry_icon", area = "setup", group = "@i18n(app.modules.setup.name)@", enabledWhen = "fblConnected" },
    { id = "setup_alignment_page", title = "@i18n(app.modules.alignment.name)@", menuId = "setup_alignment_page", icon = "setup_alignment_icon", area = "setup", enabledWhen = "fblConnected" },
    { id = "setup_mixer_trims_page", title = "@i18n(app.modules.mixer.trims)@", menuId = "setup_mixer_trims_page", icon = "setup_mixer_trims_icon", area = "setup", enabledWhen = "fblConnected" },
    { id = "setup_controls_modes_page", title = "@i18n(app.modules.controls.modes)@", menuId = "setup_controls_modes_page", icon = "setup_controls_modes_icon", area = "setup", enabledWhen = "fblConnected" },
    { id = "setup_controls_adjustments_page", title = "@i18n(app.modules.controls.adjustments)@", menuId = "setup_controls_adjustments_page", icon = "setup_controls_adjustments_icon", area = "setup", group = "@i18n(app.modules.controls.name)@", enabledWhen = "fblConnected" },
    { id = "setup_controls_failsafe_page", title = "@i18n(app.modules.controls.failsafe)@", menuId = "setup_controls_failsafe_page", icon = "setup_controls_failsafe_icon", area = "setup", enabledWhen = "fblConnected" },
    { id = "setup_power_battery_page", title = "@i18n(app.modules.battery.name)@", menuId = "setup_power_battery_page", icon = "setup_power_battery_icon", area = "setup", group = "@i18n(app.modules.power.name)@", enabledWhen = "fblConnected" },
    { id = "tools_copy_profiles_page", title = "@i18n(app.modules.copyprofiles.name)@", menuId = "tools_copy_profiles_page", icon = "tools_copy", area = "tools", enabledWhen = "fblConnected" },
    { id = "tools_select_profile_page", title = "@i18n(app.modules.profile_select.name)@", menuId = "tools_select_profile_page", icon = "tools_select_profile", area = "tools", enabledWhen = "fblConnected" },
    { id = "flight_log", title = "@i18n(app.modules.flight_log.name)@", menuId = "tools_flight_log_page", icon = "tools_flight_log_icon", area = "tools" },
    { id = "diagnostics_fblstatus_page", title = "@i18n(app.modules.fblstatus.name)@", menuId = "diagnostics_fblstatus_page", area = "tools", enabledWhen = "fblConnected" },
    { id = "diagnostics_elrs_link_page", title = "@i18n(app.modules.elrs_link.name)@", menuId = "diagnostics_elrs_link_page", area = "tools" },
    { id = "diagnostics_system_status_page", title = "@i18n(app.modules.system_status.name)@", menuId = "diagnostics_system_status_page", area = "tools" },
    { id = "settings_general_page", title = "@i18n(app.modules.general.name)@", menuId = "settings_general_page", area = "settings", group = "@i18n(app.modules.settings.name)@" },
    { id = "settings_dashboard_theme_page", title = "@i18n(app.modules.dashboard_theme.name)@", menuId = "settings_dashboard_theme_page", area = "settings" },
    { id = "settings_audio_volume_page", title = "@i18n(app.modules.audio_volume.name)@", menuId = "settings_audio_volume_page", area = "settings" },
  },
}

return {
    LrSdkVersion = 15.0,
    LrSdkMinimumVersion = 15.0,

    LrToolkitIdentifier = "io.github.fadeddexofan.lightroomagent",
    LrPluginName = "Lightroom Agent",

    LrPluginInfoUrl = "https://github.com/fadedDexofan/lightroom-agent",

    VERSION = { major = 0, minor = 6, revision = 0, build = 0 },

    LrPluginInfoProvider = "PluginInfoProvider.lua",
    LrInitPlugin = "PluginInit.lua",
    LrMetadataProvider = "AiMetadataDefinition.lua",
    LrForceInitPlugin = true,
    LrShutdownPlugin = "PluginShutdown.lua",
    LrShutdownApp = "PluginShutdown.lua",

    LrLibraryMenuItems = {
        {
            title = "Lightroom Agent — Show Status",
            file = "MenuShowStatus.lua",
        },
    },
}

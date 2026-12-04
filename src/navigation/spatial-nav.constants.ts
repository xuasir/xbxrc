export const SPATIAL_NAV_SCOPE_IDS = {
  appShell: 'app.shell',
  userMenu: 'user.menu',
  login: 'login.scope',
  settingSingleSelect: 'setting.single-select',
  streamPage: 'stream.page',
} as const

export const SPATIAL_NAV_NODE_IDS = {
  topNav: {
    brand: 'top-nav.brand',
    xhome: 'top-nav.xhome',
    xcloud: 'top-nav.xcloud',
    setting: 'top-nav.setting',
    controller: 'top-nav.controller',
    profile: 'top-nav.profile',
    my: 'top-nav.my',
  },
  userMenu: {
    idle: 'user-menu.idle',
    info: 'user-menu.info',
    status: 'user-menu.status',
    logout: 'user-menu.logout',
    my: 'user-menu.my',
  },
  settingTabs: {
    general: 'setting.tabs.general',
    streamingExperience: 'setting.tabs.streamingExperience',
    connectionHost: 'setting.tabs.connectionHost',
    advancedDiagnostics: 'setting.tabs.advancedDiagnostics',
  },
  pagePrimary: {
    xhome: 'xhome.primary',
    xcloud: 'xcloud.primary',
    my: 'library.tab.account',
    setting: 'setting.tabs.general',
    controller: 'controller.tabs.connection',
  },
  login: {
    signIn: 'login.sign-in',
  },
  streamPage: {
    /** 关闭弹层后承接焦点，避免焦点回到「菜单」按钮时被仍按住的 A 再次点开菜单 */
    focusSink: 'stream.page.focus-sink',
    menu: 'stream.action.menu',
    diagnostics: 'stream.action.diagnostics',
    xbox: 'stream.action.xbox',
    screenshot: 'stream.action.screenshot',
    fullscreen: 'stream.action.fullscreen',
    sendText: 'stream.action.send-text',
    powerOff: 'stream.action.power-off',
    exit: 'stream.action.exit',
    retry: 'stream.action.retry',
    back: 'stream.action.back',
  },
} as const

export type TopNavNodeKey = keyof typeof SPATIAL_NAV_NODE_IDS.topNav
export type SettingTabKey = keyof typeof SPATIAL_NAV_NODE_IDS.settingTabs
export type AppPageRouteName = keyof typeof SPATIAL_NAV_NODE_IDS.pagePrimary

export const APP_PAGE_NAV_ORDER: readonly AppPageRouteName[] = ['xhome', 'xcloud', 'my', 'controller', 'setting']
export const APP_PAGE_LABEL_KEYS: Record<AppPageRouteName, string> = {
  xhome: 'shell.home',
  xcloud: 'shell.cloud',
  setting: 'shell.settings',
  controller: 'shell.controller',
  my: 'shell.my',
}

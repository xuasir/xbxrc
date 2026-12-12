export type SettingFieldControl
  = | 'toggle'
    | 'singleSelect'
    | 'textInput'
    | 'numberInput'

export interface SettingSelectOptionDefinition {
  value: string | number
  label: string
  description?: string
}

export interface SettingFieldDefinition {
  label: string
  description?: string
  control: SettingFieldControl
  options?: readonly SettingSelectOptionDefinition[]
  input?: SettingFieldInputDefinition
}

export interface SettingFieldInputDefinition {
  min?: number
  max?: number
  step?: number
}

const STREAMING_ENGINE_OPTIONS = [
  { value: 'browser', label: 'Pure Browser (Stable)', description: 'Standard WebRTC, WebView playback, and browser gamepad' },
  { value: 'native', label: 'Pure Native (Beta)', description: 'Rust libwebrtc, Metal/D3D11 direct present, and native gamepad' },
] as const satisfies readonly SettingSelectOptionDefinition[]

const BITRATE_MODE_OPTIONS = [
  { value: 'Auto', label: 'Auto', description: 'Automatic' },
  { value: 'Custom', label: 'Manual', description: 'Use limit below' },
] as const satisfies readonly SettingSelectOptionDefinition[]

const PREFERRED_GAME_LANGUAGE_OPTIONS = [
  { value: '', label: 'Default', description: 'Follow the platform default language' },
  { value: 'ar-SA', label: 'Arabic (Saudi Arabia)' },
  { value: 'cs-CZ', label: 'Czech' },
  { value: 'da-DK', label: 'Danish' },
  { value: 'de-DE', label: 'German' },
  { value: 'el-GR', label: 'Greek' },
  { value: 'en-GB', label: 'English (United Kingdom)' },
  { value: 'en-US', label: 'English (United States)' },
  { value: 'es-ES', label: 'Spanish (Spain)' },
  { value: 'es-MX', label: 'Spanish (Mexico)' },
  { value: 'fi-FI', label: 'Finnish' },
  { value: 'fr-FR', label: 'French' },
  { value: 'he-IL', label: 'Hebrew' },
  { value: 'hu-HU', label: 'Hungarian' },
  { value: 'it-IT', label: 'Italian' },
  { value: 'ja-JP', label: '日本語' },
  { value: 'ko-KR', label: 'Korean' },
  { value: 'nb-NO', label: 'Norwegian' },
  { value: 'nl-NL', label: 'Dutch' },
  { value: 'pl-PL', label: 'Polish' },
  { value: 'pt-BR', label: 'Portuguese (Brazil)' },
  { value: 'pt-PT', label: 'Portuguese (Portugal)' },
  { value: 'ru-RU', label: 'Russian' },
  { value: 'sk-SK', label: 'Slovak' },
  { value: 'sv-SE', label: 'Swedish' },
  { value: 'tr-TR', label: 'Turkish' },
  { value: 'zh-CN', label: '简体中文' },
  { value: 'zh-TW', label: '繁體中文' },
] as const satisfies readonly SettingSelectOptionDefinition[]

const FORCE_REGION_IP_OPTIONS = [
  { value: '', label: 'Current network', description: 'Authorize through the current network.' },
  { value: '203.41.44.20', label: 'Australia' },
  { value: '200.221.11.101', label: 'Brazil' },
  { value: '194.25.0.68', label: 'Europe' },
  { value: '210.131.113.123', label: 'Japan' },
  { value: '168.126.63.1', label: 'Korea' },
  { value: '4.2.2.2', label: 'United States' },
  { value: '104.211.224.146', label: 'South India' },
  { value: '104.211.96.159', label: 'Central India' },
] as const satisfies readonly SettingSelectOptionDefinition[]

const CODEC_OPTIONS = [
  { value: '', label: 'Auto (recommended)', description: 'Let your device and server choose.' },
  { value: 'video/H264-64', label: 'Ultra High' },
  { value: 'video/H264-4d', label: 'High' },
  { value: 'video/H264-42e', label: 'Standard' },
  { value: 'video/H264-420', label: 'Low' },
] as const satisfies readonly SettingSelectOptionDefinition[]

const RUNTIME_TRACE_MODE_OPTIONS = [
  {
    value: 'off',
    label: 'Off',
    description: 'No logs',
  },
  {
    value: 'production',
    label: 'Production',
    description: 'Key events',
  },
  {
    value: 'dev',
    label: 'Dev',
    description: 'Detailed',
  },
] as const satisfies readonly SettingSelectOptionDefinition[]

const VIDEO_FORMAT_OPTIONS = [
  { value: '', label: 'Original aspect', description: 'Keep ratio' },
  { value: 'Stretch', label: 'Stretch to fill', description: 'Fill screen' },
  { value: 'Zoom', label: 'Crop and zoom', description: 'Crop edges' },
  { value: '16:10', label: 'Fixed 16:10', description: '16:10' },
  { value: '18:9', label: 'Fixed 18:9', description: '18:9' },
  { value: '21:9', label: 'Fixed 21:9', description: '21:9' },
  { value: '4:3', label: 'Fixed 4:3', description: '4:3' },
] as const satisfies readonly SettingSelectOptionDefinition[]

export interface SettingSectionDefinition {
  key: string
  label: string
  keys: readonly string[]
}

export interface SettingGroupDefinition {
  label: string
  sections: readonly SettingSectionDefinition[]
}

/** 历史分组定义；设置页展示顺序见 `src/pages/settings/setting-page-schema.ts`。保留以供后端分桶文档对齐或其它调用方参考。 */
export const CONFIG_GROUP_DEFINITIONS: Record<string, SettingGroupDefinition> = {
  app: {
    label: 'APP',
    sections: [
      {
        key: 'appearance',
        label: 'Appearance',
        keys: ['locale', 'theme', 'fullscreen', 'startup_page'],
      },
      {
        key: 'runtime',
        label: 'Runtime',
        keys: ['background_keepalive', 'diagnostics_lightweight'],
      },
      {
        key: 'navigation',
        label: 'Navigation',
        keys: ['ui_haptics', 'ui_audio'],
      },
    ],
  },
  auth: {
    label: 'AUTH',
    sections: [
      {
        key: 'region',
        label: 'Region',
        keys: ['force_region_ip'],
      },
    ],
  },
  streaming: {
    label: 'STREAMING',
    sections: [
      {
        key: 'default',
        label: 'Default',
        keys: [
          'streaming_engine',
          'resolution',
          'xhome_resolution',
          'preferred_game_language',
          'enable_audio_control',
          'video_format',
          'performance_style',
        ],
      },
      {
        key: 'advanced',
        label: 'Advanced',
        keys: [
          'force_region_ip',
          'ipv6',
          'codec',
          'xhome_bitrate_mode',
          'xhome_bitrate',
          'xcloud_bitrate_mode',
          'xcloud_bitrate',
          'audio_bitrate_mode',
          'audio_bitrate',
          'xhome_turn_fallback',
          'display_options',
          'super_resolution_experimental',
          'frame_generation_enabled',
          'frame_generation_preset',
          'frame_generation_resolution',
          'render_compatibility_mode',
        ],
      },
      {
        key: 'expert',
        label: 'Expert',
        keys: ['server_url', 'server_username', 'server_credential'],
      },
    ],
  },
  input: {
    label: 'INPUT',
    sections: [
      {
        key: 'controller',
        label: 'Controller',
        keys: ['vibration', 'vibration_strength'],
      },
    ],
  },
  xcloud: {
    label: 'XCLOUD',
    sections: [
      {
        key: 'connection',
        label: 'Connection',
        keys: [],
      },
    ],
  },
  host: {
    label: 'HOST',
    sections: [
      {
        key: 'connection',
        label: 'Connection',
        keys: [],
      },
    ],
  },
}

export const CONFIG_FIELD_DEFINITIONS: Record<string, SettingFieldDefinition> = {
  locale: {
    label: 'Locale',
    description: 'Language used by the current UI',
    control: 'singleSelect',
    options: [
      {
        value: 'en',
        label: 'English',
        description: 'Use English for the application interface',
      },
      {
        value: 'zh',
        label: '简体中文',
        description: '应用界面使用简体中文',
      },
    ],
  },
  theme: {
    label: 'Theme',
    control: 'singleSelect',
    options: [
      {
        value: 'dark',
        label: 'Dark',
      },
      {
        value: 'light',
        label: 'Light',
      },
    ],
  },
  fullscreen: {
    label: 'Launch in fullscreen',
    control: 'toggle',
  },
  startup_page: {
    label: 'Startup page',
    description: 'Choose the page to open when the app starts.',
    control: 'singleSelect',
    options: [
      { value: 'xhome', label: 'Consoles' },
      { value: 'xcloud', label: 'Cloud gaming' },
      { value: 'last', label: 'Last main page' },
    ],
  },
  streaming_engine: {
    label: 'Streaming engine',
    description: 'Choose between the stable browser pipeline and the pure native low-latency engine. Switching is only allowed while idle.',
    control: 'singleSelect',
    options: STREAMING_ENGINE_OPTIONS,
  },
  resolution: {
    label: 'Cloud gaming max resolution',
    control: 'singleSelect',
    options: [
      { value: 1440, label: '1440p' },
      { value: 1081, label: 'Auto (1080p HQ)' },
      { value: 1080, label: '1080p' },
      { value: 720, label: '720p' },
    ],
  },
  xhome_resolution: {
    label: 'Console streaming max resolution',
    control: 'singleSelect',
    options: [
      { value: 1440, label: '1440p' },
      { value: 1081, label: 'Auto (1080p HQ)' },
      { value: 1080, label: '1080p' },
      { value: 720, label: '720p' },
    ],
  },
  xhome_bitrate_mode: {
    label: 'Console video bitrate',
    control: 'singleSelect',
    options: BITRATE_MODE_OPTIONS,
  },
  xhome_bitrate: {
    label: 'Console bitrate limit',
    description: 'Mb/s',
    control: 'numberInput',
    input: {
      min: 0,
      max: 200,
      step: 1,
    },
  },
  xhome_turn_fallback: {
    label: 'Allow TURN relay for console streaming',
    description: 'Allow relay when direct connection fails.',
    control: 'toggle',
  },
  xcloud_bitrate_mode: {
    label: 'Cloud video bitrate',
    control: 'singleSelect',
    options: BITRATE_MODE_OPTIONS,
  },
  xcloud_bitrate: {
    label: 'Cloud bitrate limit',
    description: 'Mb/s',
    control: 'numberInput',
    input: {
      min: 0,
      max: 200,
      step: 1,
    },
  },
  audio_bitrate_mode: {
    label: 'Audio bitrate',
    control: 'singleSelect',
    options: BITRATE_MODE_OPTIONS,
  },
  audio_bitrate: {
    label: 'Audio bitrate limit',
    description: 'kb/s',
    control: 'numberInput',
    input: {
      min: 0,
      max: 200,
      step: 1,
    },
  },
  enable_audio_control: {
    label: 'In-stream volume control',
    control: 'toggle',
  },
  preferred_game_language: {
    label: 'Preferred game language',
    control: 'singleSelect',
    options: PREFERRED_GAME_LANGUAGE_OPTIONS,
  },
  prevent_resolution_drops: {
    label: 'Prevent resolution drops (experimental)',
    description: 'Prioritize clarity. Device pressure may increase stuttering; network and service policies determine actual quality.',
    control: 'toggle',
  },
  xcloud_region_name: {
    label: 'Stream region',
    description: 'Choose a cloud gaming server. Auto uses the service recommendation.',
    control: 'singleSelect',
    options: [{ value: '', label: 'Auto' }],
  },
  force_region_ip: {
    label: 'Authorization region',
    description: 'Used for cloud service authorization.',
    control: 'singleSelect',
    options: FORCE_REGION_IP_OPTIONS,
  },
  codec: {
    label: 'Bitrate tier',
    control: 'singleSelect',
    options: CODEC_OPTIONS,
  },
  vibration: {
    label: 'Vibration',
    control: 'toggle',
  },
  vibration_strength: {
    label: 'Vibration Strength',
    control: 'singleSelect',
    options: [
      {
        value: 'realistic',
        label: 'Realistic',
        description: 'Lighter',
      },
      {
        value: 'enhanced',
        label: 'Enhanced',
        description: 'Balanced',
      },
      {
        value: 'full',
        label: 'Full',
        description: 'Strongest',
      },
    ],
  },
  video_format: {
    label: 'Picture fit mode',
    control: 'singleSelect',
    options: VIDEO_FORMAT_OPTIONS,
  },
  ipv6: {
    label: 'Prefer IPv6',
    control: 'toggle',
  },
  performance_style: {
    label: 'Compact performance overlay',
    control: 'toggle',
  },
  server_url: {
    label: 'Custom server URL',
    control: 'textInput',
  },
  server_username: {
    label: 'Custom server username',
    control: 'textInput',
  },
  server_credential: {
    label: 'Custom server credential',
    control: 'textInput',
  },
  background_keepalive: {
    label: 'Background keepalive',
    description: 'Keep the app session alive when the window moves to the background for faster return',
    control: 'toggle',
  },
  display_options: {
    label: 'Rendering and picture',
    description: 'Set the default rendering mode and picture for new streams.',
    control: 'singleSelect',
  },
  render_compatibility_mode: {
    label: 'Compatibility rendering',
    control: 'toggle',
  },
  super_resolution_experimental: {
    label: 'Super Resolution (Experimental)',
    description: 'Browser FSR1 spatial upscale; may increase GPU load. Falls back to default rendering on failure.',
    control: 'toggle',
  },
  frame_generation_enabled: {
    label: 'Frame Generation (Experimental)',
    description: 'Uses native bidirectional optical flow with fixed lookahead to synthesize intermediate frames.',
    control: 'toggle',
  },
  frame_generation_preset: {
    label: 'Frame generation lookahead',
    description: 'Balance input responsiveness and smoothness when frame generation is enabled.',
    control: 'singleSelect',
    options: [
      { value: 'lowLatency', label: 'Low latency', description: '1-frame lookahead' },
      { value: 'balanced', label: 'Balanced', description: '2-frame lookahead' },
      { value: 'smooth', label: 'Smooth', description: '3-frame lookahead' },
    ],
  },
  frame_generation_resolution: {
    label: 'Optical flow resolution',
    description: 'Working height for optical flow estimation. Auto adapts to GPU budget.',
    control: 'singleSelect',
    options: [
      { value: 'auto', label: 'Auto', description: 'Adaptive budget governor' },
      { value: '540p', label: '540p', description: 'Lowest GPU load' },
      { value: '720p', label: '720p', description: 'Balanced quality' },
      { value: '1080p', label: '1080p', description: 'Highest precision' },
    ],
  },
  ui_haptics: {
    label: 'UI haptic feedback',
    control: 'toggle',
  },
  ui_audio: {
    label: 'UI sound feedback',
    control: 'toggle',
  },
  diagnostics_lightweight: {
    label: 'Lightweight background capture',
    control: 'toggle',
  },
  runtime_trace_mode: {
    label: 'Runtime trace logging',
    control: 'singleSelect',
    options: [...RUNTIME_TRACE_MODE_OPTIONS],
  },
}

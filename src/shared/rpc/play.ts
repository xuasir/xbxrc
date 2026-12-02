export type PlayPage = 'xhome' | 'xcloud' | 'my' | 'controller' | 'setting'
export interface RecentPlay {
  targetType: 'home' | 'cloud'
  targetId: string
  name: string
  productId?: string | null
  consoleId?: string | null
  playedAt: number
}
export type PlayTarget = Omit<RecentPlay, 'playedAt'>
export interface PlayPreferences {
  lastPage: PlayPage
  recentHome: RecentPlay | null
  recentCloud: RecentPlay | null
}
export interface PlayPreferencesPatch {
  lastPage?: PlayPage
  recent?: PlayTarget
}

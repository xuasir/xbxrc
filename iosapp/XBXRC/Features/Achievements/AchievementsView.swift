import SwiftUI

enum XboxPresentation {
  static func playtime(_ minutes: Int?, locale: Locale? = nil) -> String {
    if let locale {
      guard let minutes else { return appLocalizedString("时长未知", locale: locale) }
      if minutes < 60 {
        return appLocalizedFormat(
          "%@ 分钟", locale: locale, minutes.formatted(.number.locale(locale)))
      }
      let hours = Double(minutes) / 60
      let value =
        hours < 10
        ? hours.formatted(.number.locale(locale).precision(.fractionLength(1)))
        : Int(hours.rounded()).formatted(.number.locale(locale))
      return appLocalizedFormat("%@ 小时", locale: locale, value)
    }
    guard let minutes else {
      return "时长未知"
    }
    if minutes < 60 {
      return "\(minutes) 分钟"
    }
    let hours = Double(minutes) / 60
    if hours < 10 {
      return "\(hours.formatted(.number.precision(.fractionLength(1)))) 小时"
    }
    return "\(Int(hours.rounded())) 小时"
  }
}

struct GameAchievementsView: View {
  let game: GameSummary
  var body: some View { PersonalGameDetailView(game: game, section: .achievements) }
}

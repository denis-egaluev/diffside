import DiffsideCore
import Foundation

extension PicturePair {
  func zoomLabel(bundle: Bundle = .main) -> String {
    reduced
      ? String(localized: "Превью (100 %)", bundle: bundle)
      : String(localized: "Оригинал (100 %)", bundle: bundle)
  }

  func differenceLabels(for result: Difference, bundle: Bundle = .main)
    -> (summary: String, detail: String)
  {
    let changed = result.changed.formatted()
    let total = result.total.formatted()
    let detail = reduced
      ? String(localized: "Изменено пикселей в превью — \(changed) из \(total)", bundle: bundle)
      : String(localized: "Изменено пикселей — \(changed) из \(total)", bundle: bundle)

    if result.changed == 0 {
      let match = reduced
        ? String(localized: "Превью совпадают", bundle: bundle)
        : String(localized: "Все пиксели совпадают", bundle: bundle)
      return (match, detail)
    }

    let fraction = Double(result.changed) / Double(result.total)
    let minimum = 0.0001
    let percent = max(fraction, minimum).formatted(.percent.precision(.fractionLength(0...2)))
    let share = fraction < minimum ? "< \(percent)" : percent
    let summary = reduced
      ? String(localized: "Изменено пикселей в превью · \(changed) (\(share))", bundle: bundle)
      : String(localized: "Изменено пикселей · \(changed) (\(share))", bundle: bundle)
    return (summary, detail)
  }
}

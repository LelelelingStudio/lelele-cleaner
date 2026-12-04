import SwiftUI

/// 大小档位（自定义筛选）
enum SizeBand: String, CaseIterable, Identifiable {
    case all, tiny, small, medium, large, huge, custom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return t("band.all")
        case .tiny: return "< 10 MB"
        case .small: return "10 – 100 MB"
        case .medium: return "100 – 500 MB"
        case .large: return "500 MB – 1 GB"
        case .huge: return "> 1 GB"
        case .custom: return t("band.custom")
        }
    }

    func contains(_ bytes: Int64, min customMin: Int, max customMax: Int) -> Bool {
        let mb = Double(bytes) / 1_048_576
        switch self {
        case .all: return true
        case .tiny: return mb < 10
        case .small: return mb >= 10 && mb < 100
        case .medium: return mb >= 100 && mb < 500
        case .large: return mb >= 500 && mb < 1024
        case .huge: return mb >= 1024
        case .custom:
            let lo = Double(min(customMin, customMax))
            let hi = Double(max(customMin, customMax))
            return mb >= lo && mb <= hi
        }
    }
}

/// 风险筛选：nil = 全部
enum RiskFilter: String, CaseIterable, Identifiable {
    case all, safe, care, data
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return t("filter.risk.all")
        case .safe: return t("risk.safe")
        case .care: return t("risk.care")
        case .data: return t("risk.data")
        }
    }

    func match(_ risk: Risk) -> Bool {
        switch self {
        case .all: return true
        case .safe: return risk == .safe
        case .care: return risk == .care
        case .data: return risk == .data
        }
    }
}

/// 组合筛选条件
struct ItemFilter: Equatable {
    var risk: RiskFilter = .all
    var band: SizeBand = .all
    var customMin: Int = 100
    var customMax: Int = 500

    var isActive: Bool { risk != .all || band != .all }

    func match(_ item: ScanItem) -> Bool {
        risk.match(item.risk) && band.contains(item.size, min: customMin, max: customMax)
    }

    func apply(_ list: [ScanItem]) -> [ScanItem] {
        guard isActive else { return list }
        return list.filter { match($0) }
    }
}

/// 「分类筛选」小面板
struct FilterPopover: View {
    @Binding var filter: ItemFilter
    var summary: String
    var onSelectAll: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("filter.title")).font(.system(size: 12, weight: .semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text(t("filter.risk")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Picker("", selection: $filter.risk) {
                    ForEach(RiskFilter.allCases) { r in Text(r.title).tag(r) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(t("filter.size")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Picker("", selection: $filter.band) {
                    ForEach(SizeBand.allCases) { b in Text(b.title).tag(b) }
                }
                .pickerStyle(.menu)
                .labelsHidden()

                if filter.band == .custom {
                    HStack(spacing: 6) {
                        TextField("", value: $filter.customMin, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                        Text("–").foregroundStyle(.secondary)
                        TextField("", value: $filter.customMax, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                        Text("MB").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }

            HStack {
                Text(summary).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
                Button(t("filter.reset")) {
                    filter = ItemFilter()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Theme.accent)
            }

            if let onSelectAll {
                Button {
                    onSelectAll()
                } label: {
                    Text(t("filter.selectAll")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 272)
    }
}

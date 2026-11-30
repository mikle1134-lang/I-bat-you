import AppKit
import IBatYouCore
import SwiftUI

/// Large, easy-to-click monthly calendar popover for picking custom Start and End dates (Korean & English).
struct EasyDateRangePopoverView: View {
    let title: String
    @Binding var startDate: Date
    @Binding var endDate: Date
    var accent: Color = AppTheme.accent
    var language: AppLanguage = .korean
    var onApply: () -> Void

    private enum EditingTarget {
        case start, end
    }

    @State private var editingTarget: EditingTarget = .start
    @State private var displayedMonthStart: Date = Date()

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1 // Sunday first
        return cal
    }()

    private var weekdaySymbols: [String] {
        language == .english
            ? ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            : ["일", "월", "화", "수", "목", "금", "토"]
    }

    private func formatCardDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = language.locale
        f.dateFormat = language == .english ? "MMM d (EEE)" : "M월 d일 (E)"
        return f.string(from: date)
    }

    private func formatMonthTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = language.locale
        f.dateFormat = language == .english ? "MMMM yyyy" : "yyyy년 M월"
        return f.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                Spacer()
                Button(language == .english ? "Today" : "오늘로 이동") {
                    displayedMonthStart = startOfMonth(for: Date())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                endpointCard(
                    label: language == .english ? "Start" : "시작일",
                    date: startDate,
                    isSelected: editingTarget == .start
                ) {
                    editingTarget = .start
                    displayedMonthStart = startOfMonth(for: startDate)
                }

                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)

                endpointCard(
                    label: language == .english ? "End" : "종료일",
                    date: endDate,
                    isSelected: editingTarget == .end
                ) {
                    editingTarget = .end
                    displayedMonthStart = startOfMonth(for: endDate)
                }
            }

            VStack(spacing: 10) {
                monthNavigationHeader
                weekdayHeaderRow
                calendarDaysGrid
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.quaternary, lineWidth: 1))

            HStack {
                Spacer()
                Button(language == .english ? "Apply" : "적용") {
                    onApply()
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.regular)
            }
        }
        .padding(16)
        .frame(width: 396)
        .onAppear {
            displayedMonthStart = startOfMonth(for: startDate)
        }
    }

    private func endpointCard(label: String, date: Date, isSelected: Bool, onTap: @escaping () -> Void) -> some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isSelected ? accent : .secondary)

                Text(formatCardDate(date))
                    .font(.system(size: 14.5, weight: .bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? accent.opacity(0.11) : Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? accent : Color.secondary.opacity(0.20), lineWidth: isSelected ? 1.6 : 1.0)
            )
        }
        .buttonStyle(.plain)
    }

    private var monthNavigationHeader: some View {
        HStack {
            Button {
                shiftDisplayedMonth(by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 34, height: 30)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help(language == .english ? "Previous Month" : "이전 달")

            Spacer()

            Menu {
                ForEach(recentMonthStarts(count: 12), id: \.self) { mStart in
                    Button {
                        displayedMonthStart = mStart
                    } label: {
                        Text(formatMonthTitle(mStart))
                    }
                }
            } label: {
                Text(formatMonthTitle(displayedMonthStart))
                    .font(.system(size: 16, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Spacer()

            Button {
                shiftDisplayedMonth(by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .bold))
                    .frame(width: 34, height: 30)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(!canMoveNextMonth)
            .opacity(canMoveNextMonth ? 1.0 : 0.35)
            .help(language == .english ? "Next Month" : "다음 달")
        }
    }

    private var canMoveNextMonth: Bool {
        displayedMonthStart < startOfMonth(for: Date())
    }

    private var weekdayHeaderRow: some View {
        let symbols = weekdaySymbols
        return HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { idx in
                Text(symbols[idx])
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(idx == 0 ? Color.red.opacity(0.8) : (idx == 6 ? Color.blue.opacity(0.8) : .secondary))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var calendarDaysGrid: some View {
        let cells = buildMonthCells(for: displayedMonthStart)
        let todayDayStart = calendar.startOfDay(for: Date())
        let rangeStartDay = calendar.startOfDay(for: startDate)
        let rangeEndDay = calendar.startOfDay(for: endDate)

        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 5) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cellDate in
                if let dayDate = cellDate {
                    let dayStart = calendar.startOfDay(for: dayDate)
                    let dayNum = calendar.component(.day, from: dayStart)
                    let isFuture = dayStart > todayDayStart
                    let isStart = dayStart == rangeStartDay
                    let isEnd = dayStart == rangeEndDay
                    let isInRange = dayStart >= rangeStartDay && dayStart <= rangeEndDay
                    let isToday = dayStart == todayDayStart

                    Button {
                        selectCalendarDay(dayStart)
                    } label: {
                        Text("\(dayNum)")
                            .font(.system(size: 14.5, weight: (isStart || isEnd || isToday) ? .bold : .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(
                                (isStart || isEnd)
                                    ? Color.white
                                    : (isFuture ? Color.secondary.opacity(0.32) : Color.primary)
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background {
                                if isStart || isEnd {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(accent)
                                } else if isInRange {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(accent.opacity(0.16))
                                } else if isToday {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(accent.opacity(0.55), lineWidth: 1.2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(isFuture)
                } else {
                    Color.clear
                        .frame(height: 36)
                }
            }
        }
    }

    private func selectCalendarDay(_ dayStart: Date) {
        let now = Date()
        if editingTarget == .start {
            let startOfPicked = min(dayStart, now)
            startDate = startOfPicked
            if endDate < startOfPicked.addingTimeInterval(60) {
                let endOfPicked = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: dayStart) ?? startOfPicked.addingTimeInterval(3600)
                endDate = min(now, max(startOfPicked.addingTimeInterval(60), endOfPicked))
            }
            editingTarget = .end
        } else {
            if dayStart < calendar.startOfDay(for: startDate) {
                startDate = min(dayStart, now)
                editingTarget = .end
            } else {
                let endOfPicked = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: dayStart) ?? dayStart.addingTimeInterval(86_399)
                endDate = max(startDate.addingTimeInterval(60), min(now, endOfPicked))
            }
        }
    }

    private func shiftDisplayedMonth(by delta: Int) {
        guard let shifted = calendar.date(byAdding: .month, value: delta, to: displayedMonthStart) else { return }
        displayedMonthStart = min(shifted, startOfMonth(for: Date()))
    }

    private func startOfMonth(for date: Date) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: comps) ?? date
    }

    private func recentMonthStarts(count: Int) -> [Date] {
        let current = startOfMonth(for: Date())
        return (0..<count).compactMap { offset in
            calendar.date(byAdding: .month, value: -offset, to: current)
        }
    }

    private func buildMonthCells(for monthStart: Date) -> [Date?] {
        guard let dayRange = calendar.range(of: .day, in: .month, for: monthStart) else { return [] }
        let firstWeekday = calendar.component(.weekday, from: monthStart)
        let leadingBlanks = (firstWeekday - calendar.firstWeekday + 7) % 7

        var cells: [Date?] = Array(repeating: nil, count: leadingBlanks)
        for day in dayRange {
            if let d = calendar.date(byAdding: .day, value: day - 1, to: monthStart) {
                cells.append(d)
            }
        }
        while cells.count % 7 != 0 {
            cells.append(nil)
        }
        return cells
    }
}

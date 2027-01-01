import SwiftUI

/// A day is selected independently of whether it has a recording. Only
/// booked days get an accent ring, so empty days remain easy to distinguish.
struct ScheduleMonth: View {
    @Environment(\.waxAccent) private var accent
    @Environment(\.calendar) private var calendar
    let grid: ScheduleCalendar
    let today: Date
    @Binding var selection: Date?
    private var selected: Date { selection ?? today }

    var body: some View {
        VStack(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { monthName.fixedSize(); Spacer(minLength: 0); controls }
                VStack(alignment: .leading, spacing: 2) { monthName; HStack { controls; Spacer() } }
            }
            let days = grid.cells(in: selected)
            let titles = grid.weekdays
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: 7), spacing: 0) {
                ForEach(titles.indices, id: \.self) { i in
                    Text(titles[i].uppercased())
                        .font(.caption2.weight(.semibold)).tracking(0.5)
                        .foregroundStyle(WaxUI.muted)
                        .frame(height: 26)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityHidden(true)
                }
                ForEach(days.indices, id: \.self) { i in
                    if let date = days[i] {
                        cell(date)
                    } else {
                        Color.clear.frame(height: 44).accessibilityHidden(true)
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
    }

    private var monthName: some View {
        Text(selected.formatted(.dateTime.month(.wide).year()))
            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("calendarMonth")
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button { selection = calendar.startOfDay(for: today) } label: {
                Text("Today")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(accent.opacity(0.14), in: Capsule())
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .padding(.trailing, 6)
            monthButton(-1, "Previous month", "chevron.backward")
            monthButton(1, "Next month", "chevron.forward")
        }
        .foregroundStyle(accent)
        .buttonStyle(.plain)
    }

    private func monthButton(_ delta: Int, _ title: String, _ symbol: String) -> some View {
        Button {
            selection = grid.shifting(selected, months: delta)
        } label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    private func cell(_ date: Date) -> some View {
        let chosen = calendar.isDate(date, inSameDayAs: selected)
        let current = calendar.isDate(date, inSameDayAs: today)
        let earlier = date < calendar.startOfDay(for: today)
        let appointments = grid.appointments(on: date)
        let status = grid.status(on: date, appointments: appointments)
        let booked = status == .upcoming || status == .active
        let count = appointments.count
        // Calendar markers count bookings. Elapsed time and a Watch receipt
        // cannot establish that any audio reached the Library.
        let summary = status == .past
            ? "\(count) past \(count == 1 ? "appointment" : "appointments")"
            : "\(count) scheduled \(count == 1 ? "recording" : "recordings")"
        let day = calendar.component(.day, from: date)
        let mark = chosen && booked ? Color.black : accent
        let text: Color = chosen && booked ? .black : current || booked ? accent :
            status == .past ? accent.opacity(0.85) : earlier ? WaxUI.muted.opacity(0.8) : .white
        return Button {
            selection = date
        } label: {
            ZStack {
                Circle()
                    .fill(chosen ? (booked ? accent : Color.white.opacity(0.15)) :
                            status == .past ? accent.opacity(0.12) : .clear)
                    .overlay {
                        if booked { Circle().strokeBorder(accent, lineWidth: 1.7) }
                        else if chosen { Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1) }
                    }
                    .frame(width: 38, height: 38)
                Text(day, format: .number)
                    .font(.body.weight(chosen || current || booked ? .bold : .regular))
                    .foregroundStyle(text).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.6).frame(width: 32)
                if current {
                    Circle().fill(mark).frame(width: 4, height: 4).offset(y: 13)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("calendarDay\(day)")
        .accessibilityLabel((current ? "Today, " : "") + date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
        .accessibilityValue(count == 0 ? "No appointments" : summary)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// Окно настройки: всё то же, что в меню, но видно без иконки (её может закрыть вырез камеры).

import SwiftUI

struct SetupStep: Identifiable {
    let id: Int
    let title: String
    let hint: String
    let button: String
    let done: Bool
    let action: () -> Void
}

struct SetupView: View {
    let steps: () -> [SetupStep]
    let test: () -> Void
    var body: some View {
        // Права меняются в Системных настройках, поэтому состояние просто перечитываем раз в секунду.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let all = steps()
            VStack(alignment: .leading, spacing: 16) {
                ForEach(all) { s in
                    HStack(spacing: 12) {
                        Image(systemName: s.done ? "checkmark.circle.fill" : "\(s.id).circle")
                            .font(.title2).foregroundStyle(s.done ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title).font(.headline)
                            Text(s.hint).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(s.button, action: s.action)
                    }
                }
                Divider()
                HStack {
                    Text(all.allSatisfy(\.done) ? "Всё готово" : "Сделай шаги сверху вниз").foregroundStyle(.secondary)
                    Spacer()
                    Button("Проверка…", action: test).disabled(!all[2].done)
                }
            }
            .padding(20)
            .frame(width: 520)
        }
    }
}

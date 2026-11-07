import SwiftUI

/// New notebook: first-page template plus the one creation-only choice,
/// "infinite note" — a notebook's layout is set once and never flipped.
struct CreateNotebookSheet: View {
  let onCreate: (_ layout: HnoteLayout, _ template: String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var template = PageTemplate.all[0].value
  @State private var infinite = false

  var body: some View {
    NavigationStack {
      Form {
        Section("template") {
          Picker("template", selection: $template) {
            ForEach(PageTemplate.all) { option in Text(option.label).tag(option.value) }
          }
          .pickerStyle(.inline)
          .labelsHidden()
        }
        Section {
          Toggle(isOn: $infinite) {
            VStack(alignment: .leading, spacing: 2) {
              Text("infinite note")
              Text("one canvas that grows as you write, instead of pages. this can't be changed later.")
                .font(.footnote).foregroundStyle(.secondary)
            }
          }
          .accessibilityIdentifier("infinite-toggle")
        }
        Section {
          Button(infinite ? "create infinite note" : "create notebook") {
            onCreate(infinite ? .infinite : .pages, template)
          }
          .frame(maxWidth: .infinity)
          .accessibilityIdentifier("create-button")
        }
      }
      .navigationTitle("new")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
      }
    }
  }
}

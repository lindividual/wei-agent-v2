import SwiftUI
import WeiDesign

struct TopicsPage: View {
  @Bindable var model: WeiModel
  @State private var selected: TopicRecord?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          Button {
            model.organizeTopics()
          } label: {
            Label("整理话题", systemImage: "wand.and.stars")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .disabled(!model.canOrganizeTopics)
          .help(model.settings.offline ? "示例模式不能调用模型" : "让前台把最近对话整理成话题")

          Spacer()

          if model.topicsBusy {
            HStack(spacing: 5) {
              ProgressView().controlSize(.small)
              Text("在想…").font(.caption).foregroundStyle(.secondary)
            }
          }
          if let error = model.topicsError {
            Text(error).font(.caption).foregroundStyle(.red).lineLimit(1)
          }
        }

        if model.topics.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("还没有话题").font(.title2.weight(.semibold))
            Text("和 Wei 聊几句，点「整理话题」，它会按内容把对话分成几段。")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          .padding(.top, 36)
        } else {
          ForEach(model.topics) { topic in
            Button {
              selected = topic
            } label: {
              VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline) {
                  Text(topic.title).font(.headline)
                  Spacer()
                  Text(String(topic.ranges.count) + " 段")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }
                if !topic.summary.isEmpty {
                  Text(topic.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
                Text(topic.updatedAt, style: .time)
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
              }
              .padding(14)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Color(nsColor: .controlBackgroundColor))
              .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                  .stroke(Color(nsColor: .separatorColor))
              )
            }
            .buttonStyle(.plain)
          }
        }
      }
      .frame(maxWidth: 760, alignment: .leading)
      .padding(.horizontal, 16)
      .padding(.vertical, 16)
      .frame(maxWidth: .infinity, alignment: .top)
    }
    .sheet(item: $selected) { topic in
      TopicDetailSheet(model: model, topic: topic)
    }
    .onAppear {
      if ProcessInfo.processInfo.arguments.contains("--organize-topics") {
        model.organizeTopics()
      }
    }
  }
}

struct TopicDetailSheet: View {
  @Bindable var model: WeiModel
  let topic: TopicRecord
  @Environment(\.dismiss) private var dismiss

  private var tasks: [TaskRecord] {
    model.tasks.filter { $0.topicID == topic.id }
  }

  private var outputs: [OutputRecord] {
    model.outputs.filter { $0.topicID == topic.id }
  }

  private var messages: [(Int, TimelineItem)] {
    var indexes = Set<Int>()
    for range in topic.ranges {
      guard range.start <= range.end else { continue }
      for index in range.start...range.end where model.items.indices.contains(index) {
        indexes.insert(index)
      }
    }
    return indexes.sorted().map { ($0, model.items[$0]) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 3) {
          Text(topic.title).font(.title2.weight(.semibold))
          if !topic.summary.isEmpty {
            Text(topic.summary).font(.callout).foregroundStyle(.secondary)
          }
        }
        Spacer()
        Button("关闭") { dismiss() }
      }
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              Text("任务").font(.headline)
              ForEach(tasks) { task in
                HStack(spacing: 8) {
                  Circle().fill(task.status == .done ? Color.green : Wei.Palette.accent)
                    .frame(width: 6, height: 6)
                  Text(task.title).font(.callout).lineLimit(1)
                  Spacer()
                  Text(task.status.label).font(.caption).foregroundStyle(.secondary)
                }
              }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          }
          if !outputs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              Text("产出").font(.headline)
              ForEach(outputs) { output in
                Label(output.title, systemImage: "doc.text")
                  .font(.callout)
              }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          }
          ForEach(messages, id: \.0) { _, item in
            VStack(alignment: .leading, spacing: 3) {
              Text(item.kind == .user ? "你" : item.kind == .task ? "任务" : "Wei")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(item.text)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(item.kind == .user ? Wei.Palette.selection : Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          }
        }
      }
    }
    .padding(20)
    .frame(minWidth: 640, minHeight: 520)
  }
}

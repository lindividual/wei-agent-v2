import SwiftUI
import WeiDesign

enum TopicFilter: String, CaseIterable, Identifiable {
  case active = "活跃"
  case all = "全部"
  case archived = "已归档"

  var id: String { rawValue }
}

struct TopicsPage: View {
  @Bindable var model: WeiModel
  @State private var selected: TopicRecord?
  @State private var filter: TopicFilter = .active

  private var filteredTopics: [TopicRecord] {
    switch filter {
    case .all: return model.topics
    case .active: return model.topics.filter { !$0.isArchived }
    case .archived: return model.topics.filter { $0.isArchived }
    }
  }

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
          .help(model.settings.offline ? "根据当前交互和任务组织话题" : "让前台把最近对话整理成话题")

          Picker("筛选", selection: $filter) {
            ForEach(TopicFilter.allCases) { f in
              Text(f.rawValue).tag(f)
            }
          }
          .pickerStyle(.segmented)
          .frame(maxWidth: 200)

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

        if filteredTopics.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text(filter == .archived ? "没有已归档话题" : "还没有话题").font(.title2.weight(.semibold))
            Text(filter == .archived ? "归档的话题会收纳在这里，随时可以取消归档。" : "和 Wei 聊几句或派发任务，系统会自动分段，也可以点「整理话题」。")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          .padding(.top, 36)
        } else {
          ForEach(filteredTopics) { topic in
            topicCard(topic)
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

  private func topicCard(_ topic: TopicRecord) -> some View {
    let taskCount = model.tasks.filter { $0.topicID == topic.id }.count
    let outputCount = model.outputs.filter { $0.topicID == topic.id }.count

    return ZStack(alignment: .topTrailing) {
      Button {
        selected = topic
      } label: {
        VStack(alignment: .leading, spacing: 7) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(topic.title).font(.headline)
            if topic.isArchived {
              Text("已归档")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
            }
            if !topic.compactedSummary.isEmpty {
              Text("已精炼")
                .font(.caption2)
                .foregroundStyle(Wei.Palette.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Wei.Palette.accent.opacity(0.12))
                .clipShape(Capsule())
            }
            Spacer()
            Text(String(topic.ranges.count) + " 段")
              .font(.caption)
              .foregroundStyle(.tertiary)
              // 给右上角的 ⋯ 菜单让位：菜单是 Button 的兄弟节点，不能嵌在 label 里，
              // 否则 SwiftUI 的 Button 会把它的点击一起吞掉。
              .padding(.trailing, 24)
          }

          if !topic.compactedSummary.isEmpty {
            Text(topic.compactedSummary)
              .font(.callout)
              .foregroundStyle(.primary)
              .lineLimit(2)
          } else if !topic.summary.isEmpty {
            Text(topic.summary)
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }

          HStack(spacing: 12) {
            Text(topic.updatedAt, style: .time)
              .font(.caption2)
              .foregroundStyle(.tertiary)
            if taskCount > 0 {
              Text("\(taskCount) 个任务")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            if outputCount > 0 {
              Text("\(outputCount) 个产出")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          }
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

      Menu {
        Button(topic.isArchived ? "取消归档" : "归档话题") {
          model.toggleTopicArchive(topic.id)
        }
        Button("精炼总结") {
          model.compactTopic(topic.id)
        }
      } label: {
        Image(systemName: "ellipsis")
          .foregroundStyle(.secondary)
          // 命中区至少 28×28：原来 18pt 宽，鼠标都难对准。
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton)
      .disabled(model.topicsBusy)
      .padding(.trailing, 4)
      .padding(.top, 4)
    }
  }
}

struct TopicDetailSheet: View {
  @Bindable var model: WeiModel
  let topic: TopicRecord
  @Environment(\.dismiss) private var dismiss

  private var currentTopic: TopicRecord {
    model.topics.first(where: { $0.id == topic.id }) ?? topic
  }

  private var tasks: [TaskRecord] {
    model.tasks.filter { $0.topicID == currentTopic.id }
  }

  private var outputs: [OutputRecord] {
    model.outputs.filter { $0.topicID == currentTopic.id }
  }

  private var messages: [(Int, TimelineItem)] {
    var indexes = Set<Int>()
    for range in currentTopic.ranges {
      guard let span = model.indexRange(for: range) else { continue }
      for index in span where model.items.indices.contains(index) {
        indexes.insert(index)
      }
    }
    return indexes.sorted().map { ($0, model.items[$0]) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 8) {
            Text(currentTopic.title).font(.title2.weight(.semibold))
            if currentTopic.isArchived {
              Text("已归档")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.12))
                .clipShape(Capsule())
            }
          }
          if !currentTopic.summary.isEmpty {
            Text(currentTopic.summary).font(.callout).foregroundStyle(.secondary)
          }
        }
        Spacer()
        HStack(spacing: 8) {
          Button {
            model.compactTopic(currentTopic.id)
          } label: {
            Label("精炼总结", systemImage: "sparkles")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .disabled(model.topicsBusy)

          Button(currentTopic.isArchived ? "取消归档" : "归档话题") {
            model.toggleTopicArchive(currentTopic.id)
          }
          .buttonStyle(.bordered)
          .controlSize(.small)

          Button("关闭") { dismiss() }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
      }
      if let error = model.topicsError {
        Text(error)
          .font(.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
      Divider()
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if !currentTopic.compactedSummary.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 6) {
                Image(systemName: "sparkles")
                  .font(.caption)
                  .foregroundStyle(Wei.Palette.accent)
                Text("精炼事实与长期摘要")
                  .font(.headline)
              }
              rendered(currentTopic.compactedSummary)
                .font(.callout)
                .lineSpacing(3)
                .textSelection(.enabled)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Wei.Palette.accent.opacity(0.3), lineWidth: 1)
            )
          }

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

  private func rendered(_ text: String) -> Text {
    if let attributed = try? AttributedString(
      markdown: text,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) {
      return Text(attributed)
    }
    return Text(text)
  }
}

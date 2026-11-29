import Foundation

/// Wei 的工具面：只做「文件 / 工作集」，没有 shell。
enum WeiTools {
  // 字面量、从不修改；Any 不 Sendable，用 nonisolated(unsafe) 声明这个事实。
  nonisolated(unsafe) static let schemas: [[String: Any]] = [
    [
      "type": "function",
      "function": [
        "name": "update_context",
        "description": "重写你的工作集（Context）。写清：已知、假设、待查、来源。每次开始、阶段切换、拿到重要信息后都要更新。",
        "parameters": [
          "type": "object",
          "properties": [
            "markdown": ["type": "string", "description": "完整的工作集内容（Markdown）"]
          ],
          "required": ["markdown"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "read_file",
        "description": "读任务文件夹里的一个文件。路径必须是相对路径。",
        "parameters": [
          "type": "object",
          "properties": [
            "path": ["type": "string", "description": "相对任务文件夹的路径，例如 sources/合同.md"]
          ],
          "required": ["path"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "write_file",
        "description": "在任务文件夹里写一个文件（会覆盖）。",
        "parameters": [
          "type": "object",
          "properties": [
            "path": ["type": "string", "description": "相对路径，例如 RESULT.md"],
            "content": ["type": "string", "description": "文件内容"]
          ],
          "required": ["path", "content"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "list_files",
        "description": "列出任务文件夹里的文件。path 省略时列根目录。",
        "parameters": [
          "type": "object",
          "properties": [
            "path": ["type": "string", "description": "相对路径，省略表示任务文件夹根"]
          ],
          "required": []
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "make_folder",
        "description": "在任务文件夹里建目录。目录结构由你决定。",
        "parameters": [
          "type": "object",
          "properties": [
            "path": ["type": "string", "description": "相对路径，例如 sources"]
          ],
          "required": ["path"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "move_file",
        "description": "在任务文件夹里移动或重命名文件。",
        "parameters": [
          "type": "object",
          "properties": [
            "from": ["type": "string", "description": "原相对路径"],
            "to": ["type": "string", "description": "新相对路径"]
          ],
          "required": ["from", "to"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "publish_output",
        "description": "把任务文件夹里的一个文件提升为可检索、可预览的交付物。写完后调用；一个任务可以发布多个。",
        "parameters": [
          "type": "object",
          "properties": [
            "path": ["type": "string", "description": "相对任务文件夹的路径，例如 RESULT.md"],
            "title": ["type": "string", "description": "给用户看的标题"],
            "kind": ["type": "string", "description": "类型，例如 markdown / csv / json"]
          ],
          "required": ["path", "title"]
        ]
      ]
    ],
  ]


  static func execute(name: String, arguments: String, taskID: String, desk: Desk,
                      store: SQLiteStore) -> String {
    let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
    do {
      switch name {
      case "update_context":
        let markdown = json["markdown"] as? String ?? ""
        // 数据库是唯一权威；需要文件时从工作集面板导出。
        try store.saveContext(taskID: taskID, markdown: markdown)
        return "已更新工作集（" + String(markdown.utf8.count) + " 字节）"

      case "publish_output":
        let path = json["path"] as? String ?? ""
        let title = json["title"] as? String ?? path
        let kind = json["kind"] as? String ?? "markdown"
        _ = try desk.read(taskID: taskID, path: path)
        let output = OutputRecord(id: "out_" + UUID().uuidString.prefix(8), taskID: taskID,
                                  topicID: store.topicID(forTask: taskID),
                                  title: title, path: taskID + "/" + path,
                                  kind: kind, createdAt: Date())
        try store.insertOutput(output)
        return "已发布产出：" + title

      case "read_file":
        let path = json["path"] as? String ?? ""
        return try desk.read(taskID: taskID, path: path)

      case "write_file":
        let path = json["path"] as? String ?? ""
        let content = json["content"] as? String ?? ""
        let bytes = try desk.write(taskID: taskID, path: path, content: content)
        return "已写入 " + path + "（" + String(bytes) + " 字节）"

      case "list_files":
        let path = json["path"] as? String ?? ""
        let entries = try desk.list(taskID: taskID, path: path)
        if entries.isEmpty { return "（空）" }
        return entries.prefix(120).map { entry in
          let kind = entry.isDirectory ? "目录" : String(entry.size) + " 字节"
          return entry.relativePath + "  " + kind
        }.joined(separator: "\n")

      case "make_folder":
        let path = json["path"] as? String ?? ""
        try desk.makeFolder(taskID: taskID, path: path)
        return "已创建目录 " + path

      case "move_file":
        let from = json["from"] as? String ?? ""
        let to = json["to"] as? String ?? ""
        try desk.move(taskID: taskID, from: from, to: to)
        return "已移动 " + from + " → " + to

      default:
        return "未知工具：" + name + "。可用：update_context / read_file / write_file / list_files / make_folder / move_file / publish_output"
      }
    } catch {
      return "错误：" + String(describing: error)
    }
  }
}

/// 前台主对话 Agent 的工具面：只做「调度与编排」，不直接碰工作台文件。
enum ForegroundTools {
  // 字面量、从不修改；Any 不 Sendable，用 nonisolated(unsafe) 声明这个事实。
  nonisolated(unsafe) static let schemas: [[String: Any]] = [
    [
      "type": "function",
      "function": [
        "name": "dispatch_task",
        "description": "把需要实际动手、耗时、涉及工作台文件读写/比对/汇总/产出的工作派发为后台任务。日常闲聊或普通问答直接回复，不要派发任务。",
        "parameters": [
          "type": "object",
          "properties": [
            "title": [
              "type": "string",
              "description": "简短任务标题，20字以内，例如：对比三年期合同、整理9月报销发票"
            ],
            "brief": [
              "type": "string",
              "description": "任务的具体执行要求与目标，供后台任务 agent 执行"
            ]
          ],
          "required": ["title", "brief"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "cancel_task",
        "description": "取消一个正在排队或正在运行的后台任务。用户要求停止或放弃任务时调用。",
        "parameters": [
          "type": "object",
          "properties": [
            "task_id": [
              "type": "string",
              "description": "要取消的任务 ID；若不知道具体 ID 可为空"
            ]
          ],
          "required": []
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "steer_task",
        "description": "向一个正在执行或排队的后台任务补充说明、额外要求或插话改向。用户在对话中对后台任务补充细节或修改条件时调用。",
        "parameters": [
          "type": "object",
          "properties": [
            "task_id": [
              "type": "string",
              "description": "要插话的目标任务 ID；若不确定具体 ID 可留空，系统会自动匹配当前任务"
            ],
            "message": [
              "type": "string",
              "description": "补充的具体要求、说明或修改内容"
            ]
          ],
          "required": ["message"]
        ]
      ]
    ]
  ]
}


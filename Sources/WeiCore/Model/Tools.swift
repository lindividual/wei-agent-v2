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
    [
      "type": "function",
      "function": [
        "name": "search_history",
        "description": "检索历史对话、任务、产出、记忆库。需要引用过去的结论、找之前的产出、确认用户说过什么时调用。只读。检索词用 2–4 字的关键词效果最好；查不到可以拆开或换词再试。",
        "parameters": [
          "type": "object",
          "properties": [
            "query": ["type": "string", "description": "检索关键词，多个词用空格分开"]
          ],
          "required": ["query"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "read_output",
        "description": "读一条已发布产出的内容。path 形如 \"t_xxx/RESULT.md\"，见系统提示里的产出列表。只读。",
        "parameters": [
          "type": "object",
          "properties": [
            "path": ["type": "string", "description": "产出路径，例如 t_1700000000_ab12cd/RESULT.md"]
          ],
          "required": ["path"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "web_search",
        "description": "联网搜索。需要最新信息、政策、新闻、行情时调用。返回标题+链接+摘要，详情用 fetch_url 抓。检索词用 2–6 个字的关键词效果最好。",
        "parameters": [
          "type": "object",
          "properties": [
            "query": ["type": "string", "description": "搜索关键词"]
          ],
          "required": ["query"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "fetch_url",
        "description": "抓取一个网页的正文。配合 web_search 用：搜到链接后抓原文。只读。",
        "parameters": [
          "type": "object",
          "properties": [
            "url": ["type": "string", "description": "http/https 链接"]
          ],
          "required": ["url"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "finish_task",
        "description": "声明任务结束状态。完成或无法继续时调用：done=交付完成，partial=做了一部分，blocked=需要用户补充信息才能继续。调用后不要再发起别的操作。",
        "parameters": [
          "type": "object",
          "properties": [
            "status": ["type": "string", "description": "done / partial / blocked"],
            "note": ["type": "string", "description": "一句话说明：partial 还差什么，blocked 需要用户提供什么"]
          ],
          "required": ["status"]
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

      case "search_history":
        let query = json["query"] as? String ?? ""
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "检索词是空的。" }
        do {
          return ContextAssembler.formatSearchResults(try store.search(trimmed, limit: 10))
        } catch {
          return "搜索暂时不可用：" + String(describing: error)
        }

      case "read_output":
        let path = json["path"] as? String ?? ""
        // 只允许读「已发布」的产出：先在 output 表里核对路径，再按归属任务读文件。
        let outputs = (try? store.loadOutputs()) ?? []
        guard outputs.contains(where: { $0.path == path }) else {
          return "没有这条已发布产出：" + path + "。先用 search_history 找，或确认路径。"
        }
        let parts = path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, Desk.isValidTaskID(String(parts[0])) else {
          return "产出路径格式不对：" + path
        }
        return try desk.read(taskID: String(parts[0]), path: String(parts[1]))

      case "web_search":
        let query = json["query"] as? String ?? ""
        return try WebTools.search(query: query)

      case "fetch_url":
        let url = json["url"] as? String ?? ""
        return try WebTools.fetch(url: url)

      case "finish_task":
        // finish_task 由 TaskRunner 在循环层拦截，不会走到这里；
        // 走到说明调用方没接协议，给一句说明而不是静默成功。
        return "finish_task 由任务运行器处理，不要当普通工具调用。"

      default:
        return "未知工具：" + name + "。可用：update_context / read_file / write_file / list_files / make_folder / move_file / publish_output / search_history / read_output / web_search / fetch_url / finish_task"
      }
    } catch {
      return "错误：" + String(describing: error)
    }
  }
}

/// 前台主对话 Agent 的工具面：调度与编排 + 轻量只读检索，不直接碰工作台文件。
/// 联网工具在这里是「单点事实核实」；多来源整理、批量抓取和产出仍归后台任务。
enum ForegroundTools {
  // 字面量、从不修改；Any 不 Sendable，用 nonisolated(unsafe) 声明这个事实。
  nonisolated(unsafe) static let schemas: [[String: Any]] = [
    [
      "type": "function",
      "function": [
        "name": "dispatch_task",
        "description": "把需要实际动手、耗时、多来源整理、批量抓取，或涉及工作台文件读写/比对/汇总/产出的工作派发为后台任务。日常闲聊、普通问答或单点事实核实直接处理，不要派发任务。",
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
    ],
    [
      "type": "function",
      "function": [
        "name": "search_history",
        "description": "检索历史对话、任务、产出和记忆库。用户问「之前说过什么」「那个任务结果呢」这类要翻旧账的问题时调用。只读。检索词用 2–4 字的关键词效果最好；查不到可以拆开或换词再试。",
        "parameters": [
          "type": "object",
          "properties": [
            "query": ["type": "string", "description": "检索关键词"]
          ],
          "required": ["query"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "web_search",
        "description": "联网搜索。回答单点事实或核实少量最新信息时调用；需要多来源整理、批量抓取或产出文档时，改用 dispatch_task。",
        "parameters": [
          "type": "object",
          "properties": [
            "query": ["type": "string", "description": "搜索关键词"]
          ],
          "required": ["query"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "fetch_url",
        "description": "抓取一个网页的正文。配合 web_search 核实少量来源；需要连续抓取或整理很多网页时，改用 dispatch_task。",
        "parameters": [
          "type": "object",
          "properties": [
            "url": ["type": "string", "description": "http/https 链接"]
          ],
          "required": ["url"]
        ]
      ]
    ],
    [
      "type": "function",
      "function": [
        "name": "remember",
        "description": "把一条值得长期记住的事实记进记忆库：用户的偏好、约定、决定、身份信息、未完成事项。只记用户明确要求记住的，或对后续明显有用的稳定事实；闲聊不要记。",
        "parameters": [
          "type": "object",
          "properties": [
            "text": ["type": "string", "description": "要记住的内容，一句话说清对象和事实"]
          ],
          "required": ["text"]
        ]
      ]
    ]
  ]
}


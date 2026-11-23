# 生产阶段的文件与模块组织


> **2026-11-23 现状更新**：本文是 v1 时期的生产布局设计稿，实际落地的是
> `Wei`（main.swift 壳）→ `WeiCore`（Model/Storage/Brief/Desk/UI）→ `AgentCore`（只剩
> Provider / CodeRuntime / CredentialStore / ImageSupport）+ `WeiKernel` + `WeiDesign`；
> 旧 harness（TurnLoop、Journal、MCP、Skill、Sandbox 等）已移到 `AgentHarness`，
> 只被 CLI、旧外壳和测试使用。文中的 WeiAssistant/WeiStore/WeiSurface 三个 target
> 没有建，页面与存储都在 WeiCore 内按文件夹分。以 Package.swift 为准。

目标：从「一个 MVP 可执行文件」变成「一个 App + 几个边界清楚的库」，但不要一次拆成十个包。

## 1. 原则

1. **一个产品 App target**：Wei。WeiMVP 这个名字退休。
2. **按 IO 边界拆库，不按页面拆库**：SQLite、运行时、Surface 协议各一个 target；页面留在 App 的 feature 文件夹里。
3. **依赖只能向下**：UI → 领域 → 存储/内核；领域层不 import SwiftUI/AppKit。
4. **一个 Package.swift**。等到某个 target 真的很大、或者多人并行，再拆 local package。
5. **旧外壳归档，不继续长**：WeiApp（三栏、SessionModel）进 Legacy/，不再进 products。

## 2. 目标依赖图

~~~text
Wei (App, SwiftUI)
 ├─ WeiAssistant        领域 / 编排 / 运行时
 │   ├─ WeiStore         SQLite、migration、repository
 │   ├─ WeiSurface       UINode / 版面 AST（纯逻辑）
 │   ├─ AgentCore        provider、工具、CodeRuntime、MCP
 │   └─ WeiKernel        纯上下文/Token 逻辑
 ├─ WeiDesign           品牌/设计资产
 └─ WeiMarkdown         Markdown 解析
~~~

- App 不直接 import SQLite。
- WeiAssistant 不 import SwiftUI/AppKit；需要「在 Finder 中显示」这类动作，通过协议回调给 App。
- WeiStore 只依赖 Foundation + SQLite；不 import AgentCore。
- WeiSurface 只放 AST 和校验；SwiftUI 渲染器放在 App 的 Surface/，需要共享时再加 WeiSurfaceUI。

## 3. 仓库目录

~~~text
Sources/
  Wei/                          # 唯一的 macOS App
    App/                        # 入口、环境、命令
      WeiApp.swift
      AppEnvironment.swift
      Commands.swift
    Shell/                      # 窗口骨架：侧栏、标题条、Composer
      MainWindow.swift
      Sidebar.swift
      Composer.swift
    Features/
      Conversation/
      Brief/
      Tasks/
      Outputs/
      Settings/
    Surface/                    # UINode -> SwiftUI 渲染
      SurfaceRenderer.swift
      Components.swift
    Model/                      # App 层的 @Observable 状态；先留在这里
      AssistantModel.swift
  WeiAssistant/                 # 非 UI 领域与运行时
    Model/
      ConversationStream.swift
      TaskBoard.swift
      Scheduler.swift
    Runtime/
      TaskRunner.swift
      ToolCatalog.swift
      ToolExecutor.swift
    Brief/
      BriefDocument.swift
      BriefEngine.swift
      BriefData.swift
    Desk/
      WorkspacePaths.swift      # 纯路径/命名
      FileDesk.swift            # 文件 IO
  WeiStore/
    SQLiteStore.swift
    Migrations/
    Repositories/
      ConversationRepository.swift
      TaskRepository.swift
      ContextRepository.swift
      BriefCacheRepository.swift
    Records/                    # 行记录，不依赖领域模型
  WeiSurface/
    UINode.swift
    SurfaceDocument.swift
    SurfaceValidator.swift
  WeiDesign/
  WeiMarkdown/
  AgentCore/
  WeiKernel/
  CQuickJS/
Legacy/
  WeiApp/                       # 旧三栏外壳，只做参考，不进 products
  wei-cli/                      # 命令行原型
Tests/
  WeiAssistantTests/
  WeiStoreTests/
  WeiSurfaceTests/
  AgentCoreTests/
Resources/
scripts/
  build-app.sh
  package.sh
  release.sh
docs/
dist/
~~~

### 从现在的文件怎么搬

| 现在 | 目标 |
|---|---|
| Sources/WeiMVP/App.swift | Sources/Wei/App/WeiApp.swift |
| Layout.swift / Views.swift | Sources/Wei/Shell/ + Features/ |
| BriefView.swift | Sources/Wei/Features/Brief/ + Sources/Wei/Surface/ |
| Model.swift | 先拆成 App 的 AssistantModel；纯运行时进 WeiAssistant |
| TaskRunner.swift / Tools.swift | WeiAssistant/Runtime/ |
| MVPStore.swift | WeiStore/SQLiteStore.swift + repositories |
| Desk.swift | WeiAssistant/Desk/（路径与文件 IO 分开） |
| BriefEngine/Data/Cache.swift | WeiAssistant/Brief/；缓存记录进 WeiStore |
| Sources/WeiApp/ | Legacy/WeiApp/，target 改名 WeiClassic，不进 products |
| Sources/wei/ | Legacy/wei-cli/ 或 target 改 wei-cli，避免和 Wei 大小写冲突 |

## 4. App 内目录

~~~text
Sources/Wei/Features/Brief/
  BriefPage.swift
  BriefCellEditor.swift
  BriefToolbar.swift
~~~

- 一个 feature 只放这个页面的 View 和它的局部状态；
- 跨页面的组件放 Shell/ 或 Surface/，不要放某个 feature 里；
- Features/ 之间不互相 import；需要共享就下沉到 WeiAssistant 或 Surface。

## 5. 磁盘数据目录

### 应用支持（不进 Documents）

~~~text
~/Library/Application Support/Wei/
  wei.sqlite3
  credentials.json          # 0600
  logs/
  cache/
    brief/
  backups/
~~~

- wei.sqlite3：对话、任务、步骤、context revision、brief_cache、outputs 索引；
- 表加 schema_version，启动时 migration，迁移前备份到 backups/；
- 日志和 cache 不放到用户可见目录。

### 用户工作台（用户可见）

~~~text
~/Documents/Wei/
  tasks/
    <task-id>/
      BRIEF.md
      RESULT.md
      attachments/
      sources/
      notes/
  inbox/                    # 用户丢进来的输入
  outputs/                  # 可拿走的交付物
  exports/                  # 导出的 Markdown/CSV
~~~

- 现在 desk/tasks/ 里的 desk 是多余的；迁移时移动内容，或先留兼容路径；
- 任务多起来再按 tasks/<year>/<month>/<id>/ 分片，路径解析统一放在 WorkspacePaths；
- 交付物可以复制/链接到 outputs/，但任务文件夹仍是源；
- CONTEXT.md 不自动生成；工作集在 DB，导出才写文件。

## 6. 迁移顺序

> 第 1 步已执行：产品 target/product 改为 Wei，bundle id 改为 dev.wei.app，旧 WeiApp 进 Legacy/ 且改 target 为 WeiClassic，CLI 改 wei-cli，构建脚本改为 build-app.sh / package.sh。

1. **改名**：WeiMVP → Wei；bundle id dev.wei.app；旧 WeiApp 进 Legacy/；CLI 改 wei-cli；scripts 改成 build-app.sh / package.sh。行为不变。
2. **抽存储**：MVPStore → WeiStore，加 migration 和 repository；App 只通过协议读写。
3. **抽领域**：TaskRunner、Tools、BriefEngine、Desk 进 WeiAssistant；App 的 AssistantModel 只做订阅和 UI 状态。
4. **抽 Surface**：UINode/校验进 WeiSurface，渲染进 Wei/Surface；typed-block 回退也在这里。
5. **数据迁移**：desk/tasks → tasks；schema migration；旧路径兼容一个版本。

每一步都要求：swift build 全绿、swift test 全绿、scripts/package.sh 能出包；旧 app 不再进 products。

## 7. 先不做的

- 不拆 10 个微包；AgentCore 暂时保持现状。
- 不做 local package；一个 Package.swift 够用。
- 不把 Features/ 做成独立 target；页面不是边界。
- 不在这一步改数据库 schema 语义；先搬家，再迁移。

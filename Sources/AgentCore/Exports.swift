/// 内核的类型对 `import AgentCore` 的调用方**原样可见**。
///
/// 拆模块是为了守住边界（内核不许碰 IO），不是为了给每个调用点加一行 import ——
/// 后者会让人绕开模块，而绕过一次之后边界就不存在了。
@_exported import WeiKernel

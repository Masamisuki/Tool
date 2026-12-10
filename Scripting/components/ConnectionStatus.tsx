// 当前实例连接状态 → 状态胶囊（首页顶栏、仪表盘、设置共用）
import { instanceIsReady } from "../lib/instances"
import { useStoreSelector } from "../lib/store"
import { StatusPill, type StatusKind } from "./Kit"

export function useConnectionStatus(): { kind: StatusKind; label: string } {
  const { error, running, ready, autoRefresh } = useStoreSelector((s) => ({
    error: s.error,
    running: s.running,
    autoRefresh: s.prefs.autoRefresh,
    // 把「有可用凭证」放进选择器结果，而不是在渲染期直接调 needsSetup()：
    // 后者读的是模块全局 state，组件感知不到它变了（首次添加实例后胶囊可能一直停在「待配置」）。
    // getInstanceKey 现在有内存缓存，这里不会产生 1Hz 的钥匙串访问。
    ready: instanceIsReady(s.instances.find((i) => i.id === s.activeId) ?? s.instances[0]),
  }))
  if (!ready) return { kind: "idle", label: "待配置" }
  if (error) return { kind: "error", label: "未连接" }
  if (running) return { kind: "ok", label: "运行中" }
  // 自动刷新关掉时不会再发起轮询，此时不能一直显示「连接中」
  if (!autoRefresh) return { kind: "idle", label: "已暂停" }
  return { kind: "busy", label: "连接中" }
}

export function ConnectionPill({ compact = false }: { compact?: boolean }) {
  const s = useConnectionStatus()
  return <StatusPill kind={s.kind} label={s.label} compact={compact} />
}

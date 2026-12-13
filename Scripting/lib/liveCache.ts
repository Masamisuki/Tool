// 仅当前可见 Tab 按面板间隔自动刷新
// 用选择器订阅：speedHistory 每秒 patch，不能让挂了本 Hook 的长列表页每秒重渲染
import { useEffect, useRef } from "scripting"
import { getState, needsSetup, useStoreSelector, type TabId } from "./store"

export function useTabAutoRefresh(tab: TabId, load: () => void | Promise<void>) {
  const { visible, autoRefresh, intervalSec, config } = useStoreSelector((s) => ({
    visible: s.panelVisible && s.visibleTab === tab,
    autoRefresh: s.prefs.autoRefresh,
    intervalSec: s.prefs.intervalSec,
    config: s.config,
  }))
  function canLoad() {
    const s = getState()
    return s.panelVisible && s.visibleTab === tab && s.config === config && !needsSetup()
  }
  // 两个 effect 共享单飞标记，切实例时不阻塞新配置。
  const loading = useRef<typeof config | null>(null)
  const run = async () => {
    if (loading.current === config || !canLoad()) return
    loading.current = config
    try {
      await load()
    } catch {
      // 失败交给页面自己展示状态
    } finally {
      if (loading.current === config) loading.current = null
    }
  }
  useEffect(() => {
    if (visible) void run()
  }, [visible, tab, config])
  useEffect(() => {
    if (!visible || !autoRefresh || !canLoad()) return
    const id = setInterval(() => {
      if (getState().prefs.autoRefresh) void run()
    }, intervalSec * 1000)
    return () => clearInterval(id)
  }, [visible, tab, autoRefresh, intervalSec, config])
}

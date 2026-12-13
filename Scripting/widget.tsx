// Surge Panel 小组件：优先自己取数（小组件进程内直接请求 Surge HTTP API），
// 取数失败才回退 lib/widgetCache.ts 里的缓存快照；并用 after 策略预约下一次刷新。
import { Image, Script, Text, VStack, Widget } from "scripting"
import { EMPTY_WIDGET_SNAPSHOT, loadWidgetSettings, loadWidgetSnapshot, type WidgetSettings, type WidgetSnapshot } from "./lib/widgetCache"
import { fetchLiveSnapshot } from "./lib/widgetLive"
import { formatBytes } from "./widget/format"
import { EmptyState } from "./widget/primitives"
import { LargeView, MediumView, SmallView, type WidgetViewProps } from "./widget/views"

/** 预约下一次刷新的间隔：与原版 Surge Metrics 一致，5 分钟 */
const REFRESH_MINUTES = 5
const REFRESH_MS = REFRESH_MINUTES * 60_000
/** 缓存超过这个时长才标记为「缓存」：给系统推迟刷新的余量，避免刚刷新就显示成缓存 */
const FRESH_WINDOW_MS = REFRESH_MS + 7 * 60_000

/**
 * 点按小组件时跳回的页面地址。绝不能硬编码脚本名：用户重命名脚本后
 * scripting:///run/Surge%20Panel 会直接失效。Script.name 就是当前名称。
 */
const OPEN_URL = `scripting:///run/${encodeURIComponent(Script.name)}`

function propsOf(snapshot: WidgetSnapshot, settings: WidgetSettings, fetched: boolean): WidgetViewProps {
  const fresh = snapshot.dataAt > 0 && Date.now() - snapshot.dataAt < FRESH_WINDOW_MS
  const live = fetched && fresh && snapshot.connected && !snapshot.error
  return {
    snapshot: snapshot.dataAt > 0 ? snapshot : null,
    live,
    errorText: live ? "" : snapshot.error,
    settings,
    openURL: OPEN_URL,
  }
}

/** 锁屏三态与桌面同尺寸视图共用同一套新鲜度判定，不要各算各的 */
function AccessoryInline({ props, url }: { props: WidgetViewProps; url: string }) {
  const { snapshot, live } = props
  // 数据可能来自缓存：用 ≥ 前缀而不是「离线」，避免把「旧但有效」误报成断连
  const prefix = live ? "" : "≥ "
  if (!snapshot) return <Text widgetURL={url}>{props.errorText || "Surge 待配置"}</Text>
  if (!snapshot.connected) return <Text widgetURL={url}>{`${prefix}Surge 离线`}</Text>
  return <Text widgetURL={url}>{`${prefix}Surge ↓ ${formatBytes(snapshot.inSpeed, 0)}/s`}</Text>
}

function AccessoryCircular({ props, url }: { props: WidgetViewProps; url: string }) {
  const { snapshot, live } = props
  const connected = !!snapshot?.connected
  return (
    <VStack alignment="center" spacing={0} widgetURL={url}>
      <Image systemName={connected ? "speedometer" : "exclamationmark.circle"} />
      <Text font="caption2" fontWeight="bold">
        {snapshot && connected ? `${live ? "" : "≥ "}${formatBytes(snapshot.inSpeed, 0)}` : "—"}
      </Text>
    </VStack>
  )
}

function AccessoryRectangular({ props, url }: { props: WidgetViewProps; url: string }) {
  const { snapshot, live, errorText } = props
  const requests = !snapshot || snapshot.activeRequests < 0 ? "—" : String(Math.round(snapshot.activeRequests))
  return (
    <VStack alignment="leading" spacing={1} widgetURL={url}>
      <Text font="headline" fontWeight="bold">
        {snapshot?.instance || "Surge Panel"}
      </Text>
      <Text font="caption">
        {snapshot && snapshot.connected
          ? `${live ? "" : "≥ "}↓ ${formatBytes(snapshot.inSpeed, 0)}/s · ↑ ${formatBytes(snapshot.outSpeed, 0)}/s`
          : errorText || "暂无数据"}
      </Text>
      <Text font="caption2">
        {snapshot && snapshot.connected ? `${requests} 请求 · 累计 ${formatBytes(snapshot.totalIn, 0)}` : "先运行一次 Surge Panel"}
      </Text>
    </VStack>
  )
}

function WidgetView({ snapshot, settings, fetched }: { snapshot: WidgetSnapshot; settings: WidgetSettings; fetched: boolean }) {
  const family = String(Widget.family || "systemMedium").toLowerCase()
  const props = propsOf(snapshot, settings, fetched)

  if (family.includes("accessoryinline")) return <AccessoryInline props={props} url={OPEN_URL} />
  if (family.includes("accessorycircular")) return <AccessoryCircular props={props} url={OPEN_URL} />
  if (family.includes("accessoryrectangular")) return <AccessoryRectangular props={props} url={OPEN_URL} />

  if (!props.snapshot) {
    return (
      <VStack
        frame={{ maxWidth: "infinity", maxHeight: "infinity" }}
        widgetBackground="systemBackground"
        widgetURL={OPEN_URL}
      >
        <EmptyState
          title="暂无数据"
          detail={props.errorText || "打开脚本填写 Surge HTTP API"}
        />
      </VStack>
    )
  }

  // 用精确匹配而非 includes("large")：后者会把 iOS 27+ 的
  // systemExtraLargePortrait 一并吞进来，属于隐式误判。这里显式决定：
  // 超大组件信息与系统大组件一致用 LargeView；未知 family 安全降级到 MediumView。
  if (family === "systemsmall") return <SmallView {...props} openURL={OPEN_URL} />
  if (family === "systemlarge" || family === "systemextralargeportrait") {
    return <LargeView {...props} openURL={OPEN_URL} />
  }
  return <MediumView {...props} openURL={OPEN_URL} />
}

/**
 * 先准备一份可用的快照（缓存或实时），再 present。
 * 小组件里 hooks 不生效，且 present 之后执行上下文立即销毁，所以取数必须在 present 之前 await 完成。
 */
async function run() {
  const settings = loadWidgetSettings()
  let snapshot = EMPTY_WIDGET_SNAPSHOT
  let fetched = false
  try {
    const live = await fetchLiveSnapshot()
    if (live.snapshot) {
      snapshot = live.snapshot
      fetched = true
    } else if (live.error) {
      snapshot = { ...loadWidgetSnapshot(), error: live.error }
    }
  } catch {
    snapshot = { ...EMPTY_WIDGET_SNAPSHOT, error: "读取组件数据失败" }
  }

  try {
    // 用 after 策略预约下一次刷新（与原版 Surge Metrics 相同）。
    // 注意：iOS 只会按自己的预算「尽快」兑现，不能保证准点重跑扩展。
    Widget.present(<WidgetView fetched={fetched} snapshot={snapshot} settings={settings} />, {
      reloadPolicy: {
        policy: "after",
        date: new Date(Date.now() + REFRESH_MS),
      },
    })
  } catch {}
}

run()
  .catch(() => {})
  .finally(() => {
    // Widget API 文档要求：小组件脚本结束前调用 Script.exit()，避免进程滞留被系统判为超时。
    try {
      Script.exit()
    } catch {}
  })
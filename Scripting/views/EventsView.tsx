// 活动 → 事件中心
import { HStack, List, Section, Text, useState, VStack } from "scripting"
import { getEvents, surgeApiErrorMessage, type SurgeEvent } from "../lib/surgeApi"
import { formatEventTime } from "../lib/metrics"
import { useStoreSelector, getState } from "../lib/store"
import { useTabAutoRefresh } from "../lib/liveCache"
import { connectErrorText, type Tone } from "../lib/ui"
import { BARE_ROW, EmptyState, IconBadge, LIST_STYLE } from "../components/Kit"
import { ActivityChips } from "../components/SegmentChips"
import { listTitle } from "./ConnectionsView"

// 事件 identifier 形如 "reload-profile" / "network-changed"，按关键字挑图标
function eventVisual(e: SurgeEvent): { icon: string; tone: Tone } {
  const id = `${e.identifier} ${e.content ?? ""}`.toLowerCase()
  if (/error|fail|错误|失败/.test(id)) return { icon: "exclamationmark.triangle.fill", tone: "red" }
  if (/network|wifi|cellular|网络/.test(id)) return { icon: "wifi", tone: "blue" }
  if (/profile|reload|配置/.test(id)) return { icon: "doc.badge.gearshape", tone: "accent" }
  if (/policy|proxy|策略/.test(id)) return { icon: "arrow.triangle.branch", tone: "teal" }
  if (/memory|内存/.test(id)) return { icon: "memorychip", tone: "purple" }
  return { icon: "bell.fill", tone: "orange" }
}

export function EventsView() {
  const config = useStoreSelector((s) => s.config)
  const [events, setEvents] = useState<SurgeEvent[] | null>(null)
  const [error, setError] = useState<string | null>(null)

  async function load() {
    // 响应落地前校验连接未变：否则切实例后旧响应会盖掉新实例的事件列表
    const cfg = config
    const fresh = () => getState().config === cfg
    try {
      const r = await getEvents(cfg)
      if (!fresh()) return
      // 空响应体时 request() 返回 undefined，不能直接解引用
      setEvents((r?.events ?? []).slice().reverse())
      setError(null)
    } catch (e) {
      if (!fresh()) return
      setError(surgeApiErrorMessage(e))
    }
  }

  useTabAutoRefresh("activity", load)

  return (
    <List
      navigationTitle={listTitle("活动")}
      refreshable={async () => { await load() }}
      frame={{ maxWidth: "infinity", maxHeight: "infinity" }}
      {...LIST_STYLE}
    >
      <Section>
        <VStack {...BARE_ROW}>
          <ActivityChips />
        </VStack>
      </Section>
      {/* 有旧数据时用顶部横幅提示本次刷新失败；首屏失败则交给下面的空态，避免重复提示 */}
      {error && events !== null ? (
        <Section>
          <Text font={14} foregroundStyle="systemRed">{connectErrorText(error, "加载失败")}</Text>
        </Section>
      ) : null}
      {events === null ? (
        <Section>
          {error ? (
            <EmptyState icon="exclamationmark.triangle" title="加载失败" message={connectErrorText(error, "无法读取事件")} />
          ) : (
            <EmptyState icon="hourglass" title="加载中…" />
          )}
        </Section>
      ) : events.length === 0 ? (
        <Section>
          <EmptyState icon="bell.slash" title="暂无事件" message="配置重载、网络切换等引擎事件会出现在这里" />
        </Section>
      ) : (
        <Section header={<Text>{`${events.length} 条事件`}</Text>}>
          {events.map((e, i) => {
            const v = eventVisual(e)
            return (
              // identifier 是事件类型（reload-profile / network-changed），同类型必然重复，
              // 必须拼上时间与下标，否则列表复用会把图标、时间错位到别的行
              <HStack key={`${e.identifier}-${e.date}-${i}`} spacing={12} alignment="top">
                <IconBadge icon={v.icon} tone={v.tone} size={30} />
                <VStack alignment="leading" spacing={3} frame={{ maxWidth: "infinity", alignment: "leading" }}>
                  <Text font={14} fontWeight="medium" lineLimit={4}>
                    {e.content ?? e.identifier}
                  </Text>
                  <Text font={11} fontDesign="rounded" monospacedDigit foregroundStyle="tertiaryLabel">
                    {formatEventTime(e.date)}
                  </Text>
                </VStack>
              </HStack>
            )
          })}
        </Section>
      )}
    </List>
  )
}

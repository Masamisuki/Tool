// 活动 → 流量：顶部概览固定，下方网卡与节点共用选中的指标。
import { HStack, Image, Picker, ScrollView, Spacer, Text, useMemo, useState, VStack, type Color } from 'scripting'
import { GradientBar } from '../components/GradientBar'
import { Card, EmptyState, IconBadge, MetricTile, pageBg, SectionHeader } from '../components/Kit'
import { ActivityChips } from '../components/SegmentChips'
import { refreshNow, useStoreSelector } from '../lib/store'
import { formatBytes, formatSpeed, formatSpeedParts, ifaceDisplayName, isDirectPolicy, requestTraffic } from '../lib/metrics'
import { DOWN_TONE, TONES, UI, UP_TONE } from '../lib/ui'
import type { TrafficEntry } from '../lib/surgeApi'

const MODES = {
  current: { label: '实时', title: '活动中的节点', empty: '当前没有节点在传输' },
  total: { label: '累计', title: '节点流量排行', empty: '本次运行暂无节点流量' },
  peak: { label: '峰值', title: '节点峰值', empty: '暂无节点峰值记录' },
}
type Mode = keyof typeof MODES
const BAR_COLORS: [Color, Color][] = [
  ['#5E5CE6', '#64D2FF'], ['#0A84FF', '#64D2FF'], ['#30B0C7', '#63E6BE'],
  ['#AF52DE', '#5E5CE6'], ['#FF9F0A', '#FFD60A'],
]

function ifaceIcon(name: string) {
  const n = name.toLowerCase()
  if (n.startsWith('lo')) return 'arrow.triangle.2.circlepath'
  if (n.startsWith('pdp') || n.includes('cell')) return 'antenna.radiowaves.left.and.right'
  if (n.startsWith('en') || n.includes('wi')) return 'wifi'
  if (n.startsWith('utun') || n.startsWith('ipsec')) return 'lock.shield'
  return 'network'
}

export function rowsFor(table: Record<string, TrafficEntry> | undefined, mode: Mode, nodes: boolean) {
  return Object.entries(table ?? {}).map(([name, v]) => {
    const traffic = nodes ? requestTraffic(v) : { inBytes: v.in, outBytes: v.out }
    const down = mode === 'total' ? traffic.inBytes : mode === 'peak' ? v.inMaxSpeed : v.inCurrentSpeed
    const up = mode === 'total' ? traffic.outBytes : mode === 'peak' ? v.outMaxSpeed : v.outCurrentSpeed
    const score = (down ?? 0) + (up ?? 0)
    return { name, down, up, score, total: traffic.inBytes + traffic.outBytes }
  }).filter(row => !nodes || row.score > 0).sort((a,b) => b.score - a.score)
}

type Row = ReturnType<typeof rowsFor>[number]
export function TrafficRows({ rows, mode, nodes, connected }: { rows: Row[]; mode: Mode; nodes: boolean; connected: boolean }) {
  const spec = MODES[mode]
  const format = mode === 'total' ? formatBytes : formatSpeed
  const rank = nodes && mode === 'total'
  const title = nodes ? spec.title : `网卡 · ${spec.label}`
  const caption = !connected ? '未连接' : `${rows.length} 个${nodes ? '节点' : '接口'}`
  return <Card spacing={14}>
    <SectionHeader title={title} caption={caption} />
    {!rows.length ? <EmptyState icon={nodes ? 'chart.bar' : 'network.slash'} title={!connected ? '等待流量数据' : nodes ? spec.empty : '暂无接口数据'} /> : null}
    {rows.map(({name, down, up, score, total}, i) => {
      const direct = nodes && isDirectPolicy(name)
      const label = nodes ? '' : ifaceDisplayName(name)
      return <VStack key={name} alignment="leading" spacing={6}>
        <HStack spacing={10}>
          {rank ? <Text font={13} fontWeight="semibold" foregroundStyle={TONES.accent.fg} frame={{width:26}}>{i+1}</Text> :
            <IconBadge icon={nodes ? direct ? 'arrow.right' : 'globe' : ifaceIcon(name)} tone={nodes ? direct ? 'green' : 'accent' : 'blue'} size={32} />}
          <VStack alignment="leading" spacing={3} frame={{maxWidth:'infinity',alignment:'leading'}}>
            <Text font={15} fontWeight="semibold" lineLimit={1} minScaleFactor={0.75}>{label || name}</Text>
            <Text font={11} foregroundStyle="secondaryLabel" lineLimit={1} minScaleFactor={0.75}>{`${label ? name+' · ' : ''}${rank || mode==='total' ? '合计' : '累计'} ${formatBytes(total)}`}</Text>
          </VStack>
          <VStack alignment="trailing" spacing={3} fixedSize={{horizontal:true,vertical:false}}>
            <Text font={13} fontWeight="medium" fontDesign="rounded" monospacedDigit foregroundStyle={TONES[DOWN_TONE].fg}>{`↓ ${down == null ? '—' : format(down)}`}</Text>
            <Text font={13} fontWeight="medium" fontDesign="rounded" monospacedDigit foregroundStyle={TONES[UP_TONE].fg}>{`↑ ${up == null ? '—' : format(up)}`}</Text>
          </VStack>
        </HStack>
        {rank ? <VStack frame={{height:5}}><GradientBar ratio={score/rows[0].score} colors={BAR_COLORS[i%BAR_COLORS.length]} height={5} /></VStack> : null}
      </VStack>
    })}
  </Card>
}

export function TrafficView() {
  const [mode, setMode] = useState<Mode>('current')
  const traffic = useStoreSelector(s => s.traffic)
  const running = useStoreSelector(s => s.running)
  const inSpeed = useStoreSelector(s => s.speeds.inSpeed)
  const outSpeed = useStoreSelector(s => s.speeds.outSpeed)
  const interfaces = useMemo(() => rowsFor(traffic?.interface, mode, false), [traffic, mode])
  const nodes = useMemo(() => rowsFor(traffic?.connector, mode, true), [traffic, mode])
  const split = useMemo(() => {
    let direct = 0, proxy = 0, tests = false
    for (const [name,v] of Object.entries(traffic?.connector ?? {})) {
      const {total} = requestTraffic(v)
      if (isDirectPolicy(name)) direct += total
      else proxy += total
      if ((v.testBytes ?? 0) > 0) tests = true
    }
    const total = direct + proxy
    const ratio = total ? direct/total : 0
    return {direct,proxy,tests,total,ratio,pct:Math.round(ratio*100)}
  }, [traffic])
  const down = running ? formatSpeedParts(inSpeed) : null
  const up = running ? formatSpeedParts(outSpeed) : null
  return <ScrollView axes="vertical" refreshable={async () => { await refreshNow() }} background={pageBg()}>
    <VStack alignment="leading" spacing={UI.pageSpacing} padding={{ horizontal: UI.pagePadding, top: 8, bottom: 28 }}>
      <ActivityChips />
      <HStack spacing={10}>
        <MetricTile icon="arrow.down" tone={DOWN_TONE} title="实时下载" value={down?.value ?? '—'} unit={down?.unit} subtitle="全部网络接口" />
        <MetricTile icon="arrow.up" tone={UP_TONE} title="实时上传" value={up?.value ?? '—'} unit={up?.unit} subtitle="全部网络接口" />
      </HStack>
      {traffic ? <Card>
        <SectionHeader title="本次运行分流" caption={formatBytes(split.total)} />
        <GradientBar ratio={split.ratio} colors={[TONES.green.fg,TONES.green.fg]} track={split.total ? TONES.accent.fg : 'rgba(142,142,147,0.22)'} height={12} />
        <HStack spacing={16}>
          <SplitLegend color={TONES.green.fg} label="直连" bytes={split.direct} pct={split.pct} />
          <SplitLegend color={TONES.accent.fg} label="代理" bytes={split.proxy} pct={split.total ? 100-split.pct : 0} />
        </HStack>
        {split.tests ? <Text font={11} foregroundStyle="tertiaryLabel">已剔除代理测速流量</Text> : null}
      </Card> : null}
      <Picker title="明细指标" pickerStyle="segmented" value={mode} onChanged={(v:string)=>setMode(v as Mode)}>
        <Text tag="current">实时</Text><Text tag="total">累计</Text><Text tag="peak">峰值</Text>
      </Picker>
      <TrafficRows mode={mode} rows={interfaces} nodes={false} connected={!!traffic} />
      <TrafficRows mode={mode} rows={nodes} nodes={true} connected={!!traffic} />
    </VStack>
  </ScrollView>
}

function SplitLegend({ color, label, bytes, pct }: { color: Color; label: string; bytes: number; pct: number }) {
  return (
    <VStack alignment="leading" spacing={2} frame={{ maxWidth: "infinity", alignment: "leading" }}>
      <HStack spacing={5}>
        <Image systemName="circle.fill" font={8} foregroundStyle={color} />
        <Text font={12} foregroundStyle="secondaryLabel">{label}</Text>
        <Spacer />
        <Text font={12} fontWeight="semibold" fontDesign="rounded" monospacedDigit foregroundStyle="secondaryLabel">{`${pct}%`}</Text>
      </HStack>
      <Text font={17} fontWeight="semibold" fontDesign="rounded" monospacedDigit>{formatBytes(bytes)}</Text>
    </VStack>
  )
}

// 每个配置对象代表一次连接。对象变化（包括改地址、换实例）自动隔离。
type Read = { task: Promise<unknown>; until: number }
const reads = new WeakMap<object, Map<string, Read>>()

export function forgetReads(config: object) {
  reads.delete(config)
}

export function sharedRead<T>(config: object, path: string, load: () => Promise<T>, ttl = 0): Promise<T> {
  let map = reads.get(config)
  if (!map) {
    map = new Map()
    reads.set(config, map)
  }
  const bucket = map
  const previous = bucket.get(path)
  if (previous && previous.until > Date.now()) return previous.task as Promise<T>
  const started = Date.now()
  const entry: Read = { task: Promise.resolve(), until: Infinity }
  const task = Promise.resolve().then(load).then(value => {
    // 从发起时计时，慢请求完成后不额外延长复用期。
    entry.until = started + ttl
    if (entry.until <= Date.now() || value == null) bucket.delete(path)
    return value
  }, error => {
    bucket.delete(path)
    throw error
  })
  entry.task = task
  bucket.set(path, entry)
  return task
}

export function cadence(tab: string, segment: string, baseSec: number) {
  let traffic = 1, overview = 0
  if (tab === "settings") { traffic = 10; overview = 30 }
  else if (tab === "routing") { traffic = 5; overview = 15 }
  else if (tab === "activity") {
    traffic = segment === "traffic" ? 1 : segment === "connections" ? 3 : 5
    overview = 10
  }
  return { traffic: traffic * 1000, overview: Math.max(baseSec, overview) * 1000 }
}

export const METRICS_RETRY_MS = 5 * 60_000
export const TEMPORARY_RETRY_MS = 30_000

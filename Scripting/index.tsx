// Surge Panel 入口：全屏运行（Scripting 脚本列表点按）
import { Navigation, Script } from "scripting"
import { initStore, refreshNow } from "./lib/store"
import { SurgePanelApp } from "./app"

async function run() {
  initStore()

  // 实例最小化存活时，点小组件（scripting:///run/<名称>）只会触发 resume，不会重跑本文件。
  // 刷新必须挂在这里，否则用户从桌面回到面板看到的是最小化前的旧数据。
  Script.onResume(() => {
    void refreshNow().catch(() => {})
  })

  // 系统 sheet 下滑仍走 minimize（overFullScreen 下基本用不着，但保留不会错，
  // 将来若改成 formSheet 就靠它）；全屏页的左边缘右滑交给下面的 swipeBackBehavior。
  Script.enableMinimize()

  // 左边缘右滑：只有支持最小化的环境才设 minimize，
  // 否则手势会被框架禁用（而不是退化成 dismiss），避免误杀实例。
  const canMinimize = Script.supportsMinimization()

  // 先呈现、再刷新：refreshNow 在实例不可达时最坏要等满 30s 超时，
  // 摆在 present 之前会让冷启动白屏几十秒。
  const presented = Navigation.present({
    element: <SurgePanelApp />,
    modalPresentationStyle: "overFullScreen",
    swipeBackBehavior: canMinimize ? "minimize" : "disabled",
  })
  void refreshNow().catch(() => {})

  // present 的 Promise 在页面真正关闭时才 resolve（minimize 期间保持 pending）
  await presented
  Script.exit()
}

run().catch(() => {
  // 呈现失败也要回收实例，否则会留下一个不再承载界面的僵尸脚本进程
  try {
    Script.exit()
  } catch {}
})
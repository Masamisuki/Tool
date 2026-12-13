// Surge Panel 入口：全屏运行（Scripting 脚本列表点按）
import { Navigation, Script } from "scripting"
import { initStore } from "./lib/store"
import { SurgePanelApp } from "./app"

async function run() {
  initStore()

  // 系统 sheet 下滑仍走 minimize（overFullScreen 下基本用不着，但保留不会错，
  // 将来若改成 formSheet 就靠它）；全屏页的左边缘右滑交给下面的 swipeBackBehavior。
  Script.enableMinimize()

  // 左边缘右滑：只有支持最小化的环境才设 minimize，
  // 否则手势会被框架禁用（而不是退化成 dismiss），避免误杀实例。
  const canMinimize = Script.supportsMinimization()

  // 首次加载和恢复由 SurgePanelApp 获取轮询 owner 时触发。
  await Navigation.present({
    element: <SurgePanelApp />,
    modalPresentationStyle: "overFullScreen",
    swipeBackBehavior: canMinimize ? "minimize" : "disabled",
  })
  Script.exit()
}

run().catch(() => {
  // 呈现失败也要回收实例，否则会留下一个不再承载界面的僵尸脚本进程
  try {
    Script.exit()
  } catch {}
})
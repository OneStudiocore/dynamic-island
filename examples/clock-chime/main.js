// 整点报时 · 示例扩展
// 每 30 秒被调用一次；到整点就弹一下，别的分钟什么都不做。
function onTick() {
  var now = new Date();
  if (now.getMinutes() !== 0) return;
  island.notify("整点报时", now.getHours() + " 点整", "clock.fill", 5);
}

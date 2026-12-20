cask "dynamicisland" do
  version "1.6.0"
  sha256 "097a10a784555c5b8cf4b4d7ba5224f49e56a60b722cf9a41e3fa781e32ebe51"

  url "https://github.com/OneStudiocore/dynamic-island/releases/download/v#{version}/DynamicIsland-#{version}.dmg"
  name "灵动岛"
  desc "macOS 顶部灵动岛：天气、番茄钟、文件工作台、剪贴板、本地 AI Agent 与压缩转换工具"
  homepage "https://github.com/OneStudiocore/dynamic-island"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :tahoe"

  app "灵动岛.app"

  caveats <<~EOS
    灵动岛目前没有 Apple 开发者签名，首次启动可能被 Gatekeeper 拦下。
    装好后执行一次即可：

      xattr -dr com.apple.quarantine "#{appdir}/灵动岛.app"

    要求 macOS 26+，按 Apple Silicon 优化，Intel 未测。
  EOS
end

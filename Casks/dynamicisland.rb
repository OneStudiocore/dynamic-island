cask "dynamicisland" do
  version "1.5.1"
  # 发版后把 Tools/make-dmg.sh 打印的 sha256 填到这里，:no_check 只是临时占位
  sha256 "cce5c3f75f54f0cb2f90e9fdc540b947c4ad72916396e167d1a145b6d5a1570c"

  url "https://github.com/OneStudiocore/dynamic-island/releases/download/v#{version}/DynamicIsland-#{version}.dmg"
  name "灵动岛"
  desc "macOS 顶部灵动岛：天气、番茄钟、文件暂存、剪贴板与本地/云端 AI 面板"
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

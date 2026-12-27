cask "dynamicisland" do
  version "1.7.1"
  sha256 "da3d2e12ca05680d03e1cb0cd9143dda3671cef830d3eceb29ff12bdadd318b3"

  url "https://github.com/OneStudiocore/dynamic-island/releases/download/v#{version}/DynamicIsland-#{version}.dmg"
  name "灵动岛"
  desc "Native Swift macOS Dynamic Island with AI chat, files, automation and approval-gated Agent tools"
  homepage "https://github.com/OneStudiocore/dynamic-island"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :tahoe"

  app "灵动岛.app"

  # The release is ad-hoc signed and not notarized. Remove the downloaded-app
  # quarantine attribute after moving the bundle into the Cask app directory.
  # `|| true` keeps installation successful when xattr has nothing to remove.
  postflight do
    app_path = "#{appdir}/灵动岛.app"
    system_command "/bin/sh",
                   args: [
                     "-c",
                     "/usr/bin/xattr -dr com.apple.quarantine \"$1\" 2>/dev/null || true",
                     "dynamicisland-postflight",
                     app_path
                   ]
  end

  caveats <<~EOS
    灵动岛目前为 ad-hoc 签名、未经过 Apple 公证。Cask 已尝试自动清除 quarantine；
    如果首次启动仍被 Gatekeeper 拦截，可手动执行：

      xattr -dr com.apple.quarantine "#{appdir}/灵动岛.app"

    要求 macOS 26+，主要在 Apple Silicon 上测试，Intel 未测。
  EOS
end

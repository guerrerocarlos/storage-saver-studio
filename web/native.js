// Reduced user agents can report "MacIntel" even on Apple silicon, or "Linux"
// on Android. Prefer the OS hint, then rule out mobile and embedded views.
export function nativeInstaller({
  userAgentData,
  platform,
  userAgent,
  maxTouchPoints,
}) {
  const os = userAgentData?.platform || platform || "";
  if (
    userAgentData?.mobile ||
    /Android|CrOS|iPad|iPhone|iPod|Windows|QtWebEngine/i.test(userAgent)
  )
    return null;
  if (/^Mac/i.test(os) && !(maxTouchPoints > 1))
    return {
      suffix: "macos-arm64.dmg",
      label: "Download for Apple Silicon",
      title: "macOS · Apple silicon (.dmg)",
    };
  if (/^Linux/i.test(os))
    return {
      suffix: "linux-all.deb",
      label: "Download for Linux",
      title: "Linux · Debian / Ubuntu (.deb)",
    };
  return null;
}

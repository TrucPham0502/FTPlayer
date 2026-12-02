# version, :http and :sha256 are written by Scripts/build-spm.sh; do not edit them by hand.
Pod::Spec.new do |s|
  s.name                  = "FTPlayer"
  s.version               = "1.0.1"
  s.summary               = "FTPlayer iOS video player SDK (FFmpeg demuxing, VideoToolbox decoding, Metal rendering)."
  s.homepage              = "https://github.com/TrucPham0502/FTPlayer"
  s.license               = { :type => "Proprietary", :text => "All rights reserved." }
  s.author                = "TrucPham0502"
  s.platform              = :ios, "13.0"
  s.source                = { :http => "https://github.com/TrucPham0502/FTPlayer/releases/download/1.0.1/FTPlayer.xcframework.zip",
                              :sha256 => "5e4dbb8c1613fe20c59493f1c998800372d2f105766828e134ab3f74c5fa1995" }
  s.vendored_frameworks   = "FTPlayer.xcframework"
  # The xcframework ships ios-arm64 and ios-arm64-simulator only (no Intel simulator slice).
  s.pod_target_xcconfig   = { "EXCLUDED_ARCHS[sdk=iphonesimulator*]" => "x86_64" }
  s.user_target_xcconfig  = { "EXCLUDED_ARCHS[sdk=iphonesimulator*]" => "x86_64" }
end

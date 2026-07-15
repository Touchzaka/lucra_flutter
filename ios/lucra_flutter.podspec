#
# Podspec for the lucra_flutter plugin. Run `pod lib lint lucra_flutter.podspec`
# to validate before publishing.
#
# NOTE: LucraSDK is not published to the CocoaPods trunk, so the host app's
# Podfile must add the vendored spec shipped with this plugin:
#
#   pod 'LucraSDK', :podspec => '.symlinks/plugins/lucra_flutter/ios/LucraSDK.podspec'
#
Pod::Spec.new do |s|
  s.name             = 'lucra_flutter'
  s.version          = '0.2.0'
  s.summary          = 'Flutter plugin for the Lucra SDK.'
  s.description      = <<-DESC
Flutter plugin bridging the Lucra Headless Tournaments SDK (sign-in, join
tournament, and the onboarding / KYC / add-funds / wallet flows).
  DESC
  s.homepage         = 'https://lucrasports.com'
  s.license          = { :type => 'Proprietary', :text => 'See package repository.' }
  s.author           = { 'lucra_flutter' => 'kitittat.j@gmail.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'

  s.dependency 'Flutter'
  s.dependency 'LucraSDK'

  s.platform         = :ios, '15.1'
  s.swift_version    = '5.8'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
end

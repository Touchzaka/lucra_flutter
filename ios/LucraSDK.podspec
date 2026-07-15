Pod::Spec.new do |s|
    s.name             = 'LucraSDK'
    s.version          = '5.5.1'
    s.summary          = 'LucraSDK for iOS'

    s.description      = <<-DESC
    LucraSDK for iOS. Vendored podspec — LucraSDK is not published to the
    CocoaPods trunk, so this spec points directly at Lucra's hosted xcframework
    zip. Bump `s.version` to adopt a newer SDK release.
    DESC

    s.homepage         = 'https://lucrasports.com'
    s.license          = { :type => 'Copyright', :text => 'Copyright 2024 Lucra' }
    s.authors          = 'Lucra, Inc.'

    s.module_name      = "LucraSDK"
    s.source           = { :http => "https://lucra-sdk.s3.amazonaws.com/ios/cocoapods/#{s.version}/LucraSDK.zip" }

    s.vendored_frameworks = "#{s.module_name}.xcframework", "MobileIntelligence.xcframework", "GeoComplySDK.xcframework"
    s.preserve_paths = "#{s.module_name}.xcframework/*", "MobileIntelligence.xcframework/*", "GeoComplySDK.xcframework/*"

    s.cocoapods_version = ">= 1.13.0"

    s.swift_version     = '5.8'

    s.ios.deployment_target  = '15.0'
    s.dependency 'Auth0'

end

#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint dyuti_db.podspec` to validate before publishing.
#
Pod::Spec.new do |s|
  s.name             = 'dyuti_db'
  s.version          = '0.0.1'
  s.summary          = 'Encrypted offline-first JSON document database for Flutter.'
  s.description      = <<-DESC
DyutiDB is an encrypted, offline-first, JSON-based document database for Flutter and Dart applications, backed by iOS Keychain and Apple CryptoKit AES-256-GCM.
                       DESC
  s.homepage         = 'https://github.com/dyutimoya/dyuti_db'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'DyutiDB Contributors' => 'maintainers@dyutidb.example' }
  s.source           = { :path => '.' }
  s.source_files = 'dyuti_db/Sources/dyuti_db/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'

  # Flutter.framework does not contain a i386 slice.
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386' }
  s.swift_version = '5.0'

  # If your plugin requires a privacy manifest, for example if it uses any
  # required reason APIs, update the PrivacyInfo.xcprivacy file to describe your
  # plugin's privacy impact, and then uncomment this line. For more information,
  # see https://developer.apple.com/documentation/bundleresources/privacy_manifest_files
  # s.resource_bundles = {'dyuti_db_privacy' => ['dyuti_db/Sources/dyuti_db/PrivacyInfo.xcprivacy']}
end

require 'json'

package = JSON.parse(File.read(File.join(__dir__, './package.json')))

Pod::Spec.new do |s|
  s.name         = "RNSslPinning"
  s.version      = package['version']
  s.summary      = package['description']

  s.homepage     = package['homepage']
  s.license      = package['license']
  # s.license      = { :type => "MIT", :file => "FILE_LICENSE" }
  s.author       = { "author" => "author@domain.cn" }
  s.platform     = :ios, "12.0"
  s.source       = { :git => "https://github.com/MaxToyberman/react-native-ssl-pinning", :tag => "master" }
  s.source_files  = "ios/RNSslPinning/**/*.{h,m,swift}"
  s.requires_arc = true
  s.swift_version = "5.0"
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }


  s.dependency "React"
  s.dependency "Alamofire", "~> 5.12"

end

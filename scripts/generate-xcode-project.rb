#!/usr/bin/env ruby
# Generates StreamGuard.xcodeproj for the Network Extension pivot.

require "fileutils"
require "xcodeproj"

ROOT = File.expand_path("..", __dir__)
PROJECT_PATH = File.join(ROOT, "StreamGuard.xcodeproj")

FileUtils.rm_rf(PROJECT_PATH)
project = Xcodeproj::Project.new(PROJECT_PATH)

deployment_target = "13.0"
swift_version = "5.9"

def add_swift_sources(project, target, group, relative_dir)
  root = File.expand_path("..", __dir__)
  absolute_dir = File.join(root, relative_dir)
  Dir.glob(File.join(absolute_dir, "**/*.swift")).sort.each do |path|
    rel = path.delete_prefix(root + "/")
    file_ref = group.find_file_by_path(rel) || group.new_file(rel)
    target.source_build_phase.add_file_reference(file_ref, true)
  end
end

def configure_common(target, deployment_target, swift_version)
  target.build_configurations.each do |config|
    config.build_settings["MACOSX_DEPLOYMENT_TARGET"] = deployment_target
    config.build_settings["SWIFT_VERSION"] = swift_version
    config.build_settings["CODE_SIGN_STYLE"] = "Automatic"
    config.build_settings["ENABLE_HARDENED_RUNTIME"] = "YES"
  end
end

root_group = project.main_group
sources_group = root_group.new_group("Sources")
system_group = root_group.new_group("SystemExtension")

app = project.new_target(:application, "StreamGuard", :osx, deployment_target)
configure_common(app, deployment_target, swift_version)
app.build_configurations.each do |config|
  config.build_settings["PRODUCT_BUNDLE_IDENTIFIER"] = "com.streamguard.app"
  config.build_settings["INFOPLIST_FILE"] = "SystemExtension/StreamGuardApp-Info.plist"
  config.build_settings["CODE_SIGN_ENTITLEMENTS"] = "SystemExtension/StreamGuardApp.entitlements"
end

filter = project.new_target(:app_extension, "StreamGuardFilter", :osx, deployment_target)
filter.product_type = "com.apple.product-type.system-extension"
filter.product_reference.path = "StreamGuardFilter.systemextension"
filter.product_reference.explicit_file_type = "wrapper.system-extension"
configure_common(filter, deployment_target, swift_version)
filter.build_configurations.each do |config|
  config.build_settings["PRODUCT_BUNDLE_IDENTIFIER"] = "com.streamguard.app.FilterExtension"
  config.build_settings["INFOPLIST_FILE"] = "SystemExtension/StreamGuardFilter/Info.plist"
  config.build_settings["CODE_SIGN_ENTITLEMENTS"] = "SystemExtension/StreamGuardFilter/StreamGuardFilter.entitlements"
  config.build_settings["SKIP_INSTALL"] = "YES"
end

add_swift_sources(project, app, sources_group, "Sources/StreamGuardApp")
add_swift_sources(project, app, sources_group, "Sources/StreamGuardShared")
add_swift_sources(project, filter, system_group, "SystemExtension/StreamGuardFilter")
add_swift_sources(project, filter, sources_group, "Sources/StreamGuardShared")

["NetworkExtension", "SystemExtensions"].each do |framework|
  ref = project.frameworks_group.new_file("System/Library/Frameworks/#{framework}.framework")
  app.frameworks_build_phase.add_file_reference(ref)
  filter.frameworks_build_phase.add_file_reference(ref) if framework == "NetworkExtension"
end

app.add_dependency(filter)
embed = app.new_copy_files_build_phase("Embed System Extensions")
embed.dst_subfolder_spec = "16"
embed.dst_path = "$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions"
build_file = embed.add_file_reference(filter.product_reference)
build_file.settings = { "ATTRIBUTES" => ["CodeSignOnCopy"] }

project.recreate_user_schemes
project.save

puts "Generated #{PROJECT_PATH}"

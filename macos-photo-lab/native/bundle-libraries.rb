# Build-time only: use Homebrew's own Mach-O relocation library so already
# relocated bottles can be copied and rewritten without install_name_tool's
# stricter __LINKEDIT layout requirements. No Ruby is needed at runtime.
require "fileutils"
require "macho"

app, uhdr, homebrew_prefix = ARGV
abort "Usage: bundle-libraries.rb APP UHDR_BUILD_DIR HOMEBREW_PREFIX" unless homebrew_prefix

frameworks = File.join(app, "Contents", "Frameworks")
executables = %w[StorageSaverStudio storage-saver-studio-cli].map do |name|
  File.join(app, "Contents", "MacOS", name)
end.select { |path| File.file?(path) }

FileUtils.mkdir_p(frameworks)
Dir.glob(File.join(frameworks, "*.dylib")).each { |file| File.unlink(file) }

def sign(path)
  abort "Failed to sign #{path}" unless system("/usr/bin/codesign", "--force", "--sign", "-", path)
end

# Resolve only dependencies known to be supplied by the build. System library
# references remain untouched. Cache destinations before recursing to handle
# shared dependencies and cycles; reject same-name libraries from different
# sources rather than silently substituting an incompatible binary.
sources = {}
prefixes = [homebrew_prefix, "/opt/homebrew", "/usr/local"].uniq.map { |p| p + "/" }

bundle = lambda do |binary, library|
  macho = MachO.open(binary)
  if library
    macho.change_dylib_id("@rpath/#{File.basename(binary)}")
  end

  macho.linked_dylibs.uniq.each do |dependency|
    source = if prefixes.any? { |prefix| dependency.start_with?(prefix) }
      dependency
    elsif dependency.start_with?("@rpath/libuhdr")
      File.join(uhdr, File.basename(dependency))
    end
    next unless source

    name = File.basename(dependency)
    actual = File.realpath(source)
    destination = File.join(frameworks, name)
    if sources.key?(name)
      abort "Conflicting libraries for #{name}: #{sources[name]} and #{actual}" unless sources[name] == actual
    else
      sources[name] = actual
      FileUtils.cp(actual, destination)
      File.chmod(File.stat(destination).mode | 0200, destination)
      bundle.call(destination, true)
    end

    relative = library ? "@loader_path/#{name}" : "@executable_path/../Frameworks/#{name}"
    macho.change_install_name(dependency, relative)
  end

  # Remove the libultrahdr build path; all dependent libraries now resolve
  # relative to the installed bundle, not the build machine.
  unless library
    macho.rpaths.select { |path| path == uhdr }.uniq.each { |path| macho.delete_rpath(path) }
  end

  # Preserve the existing signature load command while editing and then
  # replace its signature. Removing it first on some macOS releases leaves
  # a __LINKEDIT layout that Apple's install_name_tool refuses to process.
  macho.write!
  sign(binary)
end

executables.each { |path| bundle.call(path, false) }

# Studio loads AFC on demand so a camera can still use Image Capture if the
# service or library is unavailable. Include its own dependency tree too.
afc = File.join(homebrew_prefix, "opt/libimobiledevice/lib/libimobiledevice-1.0.dylib")
if File.file?(afc)
  name = File.basename(afc)
  sources[name] = File.realpath(afc)
  target = File.join(frameworks, name)
  FileUtils.cp(afc, target)
  File.chmod(0755, target)
  bundle.call(target, true)
end

# Ship the notices from the exact Homebrew kegs used above, including
# transitive codec libraries. libultrahdr is built from the pinned checkout.
notices = File.join(app, "Contents", "Resources", "ThirdPartyNotices")
FileUtils.mkdir_p(notices)
sources.each do |name, actual|
  package = name.split(".").first
  root = if package == "libuhdr"
    File.expand_path("../libultrahdr", uhdr)
  else
    File.expand_path("../..", actual)
  end
  patterns = %w[LICENSE* COPYING* COPYRIGHT* PATENTS share/doc/libjpeg-turbo/README.ijg adobe-hdr-gain-map-license/NOTICE]
  patterns.each do |pattern|
    Dir.glob(File.join(root, pattern)).each do |path|
      next unless File.file?(path)
      FileUtils.cp(path, File.join(notices, "#{package}-#{File.basename(path)}.txt"))
    end
  end
end
FileUtils.cp(File.expand_path("../../shared/notices/aom-PATENTS.txt", __dir__), notices)

class StorageSaverStudio < Formula
  desc "Native macOS RAW editor and JPEG/AVIF HDR photo lab"
  homepage "https://github.com/guerrerocarlos/storage-saver-studio"
  head "ssh://git@github.com/guerrerocarlos/storage-saver-studio.git", branch: "main"

  depends_on "cmake" => :build
  depends_on "pkgconf" => :build
  depends_on macos: :sequoia
  depends_on "jpeg-turbo"
  depends_on "libavif"
  depends_on "libraw"

  resource "libultrahdr" do
    url "https://codeload.github.com/google/libultrahdr/tar.gz/e5f5a022fe96fc4dc2ee35c19f733a50df807abe"
    sha256 "5a7b6347a4a32c6936b81392cd6394250649380202f86c8214042aa645cc385c"
  end

  def install
    resource("libultrahdr").stage(buildpath/".deps/libultrahdr")
    jpeg = Formula["jpeg-turbo"].opt_prefix
    avif = Formula["libavif"].opt_prefix
    raw = Formula["libraw"].opt_prefix
    ENV["PHOTO_LAB_LIBRAW_PREFIX"] = raw
    ENV["PHOTO_LAB_JPEG_PREFIX"] = jpeg
    ENV["PHOTO_LAB_AVIF_PREFIX"] = avif
    ENV["PHOTO_LAB_HOMEBREW_PREFIX"] = HOMEBREW_PREFIX
    system "cmake", "-S", ".deps/libultrahdr", "-B", ".deps/build",
                    "-DCMAKE_BUILD_TYPE=Release",
                    "-DCMAKE_PREFIX_PATH=#{jpeg};#{avif}",
                    "-DUHDR_BUILD_DEPS=OFF",
                    "-DUHDR_BUILD_EXAMPLES=OFF",
                    "-DUHDR_BUILD_TESTS=OFF",
                    "-DUHDR_ENABLE_GLES=OFF",
                    "-DUHDR_ENABLE_HEIF=OFF",
                    "-DUHDR_WRITE_ISO=ON",
                    "-DUHDR_WRITE_XMP=ON"
    system "cmake", "--build", ".deps/build", "--parallel", ENV.make_jobs.to_s
    system "/bin/bash", "macos-photo-lab/build.sh", prefix/"Storage Saver Studio.app"

    (bin/"storage-saver-studio").write <<~SH
      #!/bin/bash
      exec /usr/bin/open "#{opt_prefix}/Storage Saver Studio.app" "$@"
    SH
    (bin/"sss-cli").write <<~SH
      #!/bin/bash
      exec "#{opt_prefix}/Storage Saver Studio.app/Contents/MacOS/storage-saver-studio-cli" "$@"
    SH
    (bin/"storage-saver-studio-cli").write <<~SH
      #!/bin/bash
      exec "#{opt_prefix}/Storage Saver Studio.app/Contents/MacOS/storage-saver-studio-cli" "$@"
    SH
  end

  def caveats
    <<~EOS
      Launch Storage Saver Studio from Terminal with:
        storage-saver-studio

      Or open the application bundle:
        open "#{opt_prefix}/Storage Saver Studio.app"

      The application uses the existing Photo Lab / Storage Saver Studio settings and carousel.
      Quit any other running Storage Saver Studio or Photo Lab instance before opening this copy.
      To update to the latest main branch:
        brew upgrade --fetch-HEAD #{full_name}
    EOS
  end

  # Homebrew's Mach-O fixups may invalidate the build-time signatures.
  # Sign the bundled native libraries and executables after installation.
  def post_install
    app = prefix/"Storage Saver Studio.app"
    (app/"Contents/Frameworks").glob("*.dylib").each do |library|
      system "/usr/bin/codesign", "--force", "--sign", "-", library
    end
    %w[StorageSaverStudio storage-saver-studio-cli].each do |executable|
      system "/usr/bin/codesign", "--force", "--sign", "-", app/"Contents/MacOS"/executable
    end
    system "/usr/bin/codesign", "--force", "--sign", "-", app
  end

  test do
    assert_match "Usage: storage-saver-studio-cli", shell_output("#{bin}/storage-saver-studio-cli --help")
    system "/usr/bin/codesign", "--verify", "--deep", "--strict", prefix/"Storage Saver Studio.app"
  end
end

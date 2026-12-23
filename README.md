<p align="center">
  <img src="docs/app-icon.png" width="112" alt="Wrath app icon">
</p>

<h1 align="center">Wrath</h1>

<p align="center">
  <a href="https://intradeus.github.io/http-protocol-redirector?r=altstore://source?url=https://raw.githubusercontent.com/DjangoCustard225/Wrath/main/altsource/source.json"><picture><source media="(min-width: 601px)" srcset="docs/buttons/altstore.svg" width="160" height="48"><img src="docs/buttons/altstore-compact.svg" width="30%" alt="Add to AltStore"></picture></a>
  <a href="https://intradeus.github.io/http-protocol-redirector?r=sidestore://source?url=https://raw.githubusercontent.com/DjangoCustard225/Wrath/main/altsource/source.json"><picture><source media="(min-width: 601px)" srcset="docs/buttons/sidestore.svg" width="160" height="48"><img src="docs/buttons/sidestore-compact.svg" width="30%" alt="Add to SideStore"></picture></a>
  <a href="https://intradeus.github.io/http-protocol-redirector?r=feather://source/https://raw.githubusercontent.com/DjangoCustard225/Wrath/main/altsource/source.json"><picture><source media="(min-width: 601px)" srcset="docs/buttons/feather.svg" width="160" height="48"><img src="docs/buttons/feather-compact.svg" width="30%" alt="Add to Feather"></picture></a>
</p>

Wrath is a native media downloader for iOS, powered by yt-dlp, FFmpeg and gallery-dl. Paste a link, choose your options and save the file to your device.

Add the source above to AltStore, SideStore or Feather and install Wrath from it. The source installs the `ios26+` build, which needs iOS 26 or later. On iOS 17 to 25, install the `ios17+` IPA below.

Or download an unsigned IPA from [the latest release](https://github.com/DjangoCustard225/Wrath/releases/latest) and sign it with your preferred sideloading tool. Choose `ios17+` for iOS 17 or later, or `ios26+` for the Liquid Glass interface on iOS 26 or later. Both versions use the same app ID, so installing one replaces the other.

## Screenshots

<picture>
  <source media="(max-width: 600px)" srcset="docs/screenshots/wrath-phone.png">
  <img src="docs/screenshots/wrath-wide.png" width="100%" alt="Wrath's Downloads, download options, download progress, Library and Settings screens">
</picture>

## About

Wrath doesn’t host or provide any content. It’s simply a native wrapper around yt-dlp, FFmpeg and gallery-dl; downloads come from the links you provide.

Credit goes to the developers and contributors behind:

- [yt-dlp](https://github.com/yt-dlp/yt-dlp) for media extraction and website support.
- [FFmpeg](https://ffmpeg.org/) for media processing.
- [gallery-dl](https://github.com/mikf/gallery-dl) for photo galleries.

Wrath’s source is [MIT licensed](LICENSE). Bundled components retain their [own licenses](Wrath/Resources/Licenses).

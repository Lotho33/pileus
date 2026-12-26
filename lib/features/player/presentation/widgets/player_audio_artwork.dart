import 'package:cached_network_image/cached_network_image.dart';
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';

import '../../../../core/utils/image_sizing.dart';
import 'package:cached_network_image_platform_interface/cached_network_image_platform_interface.dart'
    show ImageRenderMethodForWeb;

class PlayerAudioArtwork extends StatelessWidget {
  final String? poster;
  final String? title;
  final String artist;
  const PlayerAudioArtwork(
      {super.key, this.poster, this.title, this.artist = ''});

  @override
  Widget build(BuildContext context) {
    final hasPoster = poster != null && poster!.isNotEmpty;
    // Half the short side: fills a phone or a window without pushing the
    // title off a landscape one.
    final side =
        (MediaQuery.sizeOf(context).shortestSide * 0.5).clamp(140.0, 420.0);
    return Container(
      color: Colors.black,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: side,
              height: side,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: Colors.white10,
                borderRadius: BorderRadius.circular(12),
              ),
              child: hasPoster
                  ? CachedNetworkImage(
                      // Web-only, no-op on every other platform — see image_sizing.dart's
                      // "ImageRenderMethodForWeb.HttpGet" section for why every
                      // CachedNetworkImage call site in the app sets this.
                      imageRenderMethodForWeb: ImageRenderMethodForWeb.HttpGet,
                      imageUrl:
                          posterSrc(poster!, cacheWidthFor(context, side)),
                      fit: BoxFit.cover,
                      memCacheWidth: cacheWidthFor(context, side),
                      errorWidget: (context, url, error) => const Icon(
                          Icons.music_note_outlined,
                          color: Colors.white38,
                          size: 80),
                    )
                  : const Icon(Icons.music_note_outlined,
                      color: Colors.white38, size: 80),
            ),
            if (title != null && title!.isNotEmpty) ...[
              const SizedBox(height: 20),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  title!,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            if (artist.isNotEmpty) ...[
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Text(
                  artist,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60, fontSize: 15),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

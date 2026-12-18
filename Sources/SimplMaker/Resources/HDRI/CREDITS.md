# HDRI credits

The photographed rooms of the Render view are HDRIs from [Poly Haven](https://polyhaven.com), published under CC0
(public domain, https://polyhaven.com/license). No credit is required; it is given anyway, with thanks.

| File | HDRI | Author |
| --- | --- | --- |
| studio_small_09_1k.hdr | [Studio Small 09](https://polyhaven.com/a/studio_small_09) | Sergej Majboroda |
| photo_studio_01_1k.hdr | [Photo Studio 01](https://polyhaven.com/a/photo_studio_01) | Sergej Majboroda |
| brown_photostudio_02_1k.hdr | [Brown Photostudio 02](https://polyhaven.com/a/brown_photostudio_02) | Sergej Majboroda |
| kloofendal_overcast_puresky_1k.hdr | [Kloofendal Overcast (Pure Sky)](https://polyhaven.com/a/kloofendal_overcast_puresky) | Greg Zaal |

The files are Poly Haven's 1k Radiance .hdr downloads (1024 × 512, run-length encoded RGBE), unchanged, from
https://api.polyhaven.com/files/<id>. The app reads them with its own decoder (Viewport/RadianceHDR.swift) and bakes
them on the GPU when a room is picked (Viewport/EnvironmentLight.swift).

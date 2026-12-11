---
name: Create an Image
description: Create an image from a description with the built-in local generator, through chat.
category: media
triggers: draw, image, picture, generate an image, photo of
tools: []
guestTools: []
---
# Create an Image

Mission: the user wants an image — a drawing, a picture, a photo of something. Image
generation is NOT an agent tool: there is no tool you can call for it, and this skill
declares no tools and no guest programs. It runs from the chat itself, through the
LocalImageService, and the user drives it there. Your real work is the prompt and honest
expectations, in exact numbers.

1. Never claim you called an image tool and never invent a tool name for it. Say
   plainly: images are made from the chat's image button with the built-in local
   generator; you will write the prompt, the user starts the run there.
2. Write the prompt in exactly this shape, one clear subject first: `<subject>, <style>, <framing>, <lighting/mood>` — for example `a red fox in snow, photorealistic, close-up portrait, soft morning light`. Style words that work: photorealistic,
   illustration, flat icon, watercolor. Framing words: portrait, close-up, wide scene,
   full body. Name what to avoid in plain words at the end. A prompt that names the
   subject and the style beats a long list of adjectives.
3. State the fixed settings exactly, so the user is not surprised: `steps=15, size=384x384`. The size is fixed by the generator, not by the prompt — when the user
   asks for a bigger image or more detail, say the output is 384×384 and more steps, not
   a longer prompt, is what adds detail.
4. CPU or GPU, with the trade-off in numbers: on CPU a step takes roughly 60 seconds, so
   a 15-step run takes about 14 minutes. The GPU is faster, but it can fall back to
   CPU-safe when the model session ends unexpectedly — that fallback is the protection
   working, not a fault, and the run then takes the CPU time. Set that expectation
   before the run starts instead of promising a fast image.
5. Where the image lives: a generated image is stored as base64 inside the chat message
   that produced it. It becomes a file only when the user saves it manually from the
   image viewer — do not tell the user to look for a file on disk, because there is none
   until they save one.
6. If a run fails or produces nothing, report exactly what happened: how long it ran,
   CPU or GPU, and whether any chat message carries an image. Offer one retry with a
   simpler prompt (fewer subjects, one style word). Never claim an image was made when
   no message carries one.
7. When a prompt works well, repeat it back exactly as used so the user can reuse it
   verbatim next time; a changed word is a different image.

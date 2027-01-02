# iOSference

<p align="center">
  <a href="https://youtube.com/shorts/8xFV0_iFPEk?feature=share">
    <img src="https://i.ytimg.com/vi/8xFV0_iFPEk/maxresdefault.jpg" alt="iOSference answering a question about a photo on an iPhone XS. Opens the preview video on YouTube." width="720">
  </a>
  <br>
  <a href="https://youtube.com/shorts/8xFV0_iFPEk?feature=share"><b>▶ Watch the app preview, recorded on an iPhone XS</b></a>
</p>

> **Under development.** iOSference is being built by Aditya Guha and is not finished yet. Features may change or break.

**The minimum device is the iPhone XS.** The app is being built and tested on that exact phone, on purpose: if it runs on Apple hardware from 2018, it is expected to run on newer iPhones too, including the latest ones. Newer models have not been tested yet.

A private chat app that runs a language model entirely on your iPhone. The internet is only needed once, to download a model. It is a SwiftUI app over a small C++ engine built on [llama.cpp](https://github.com/ggml-org/llama.cpp), tuned for the A12 chip in the iPhone XS and XR.

## Features

- Choose between two models and download them inside the app
- Ask about photos, from the camera or your library
- Ask about documents: PDF (including scans), Word, RTF and text files
- Keep several chats, stored only on the phone and left out of backups
- Stop a reply at any time, and pick up old chats where you left them

## Models

The models are not included in this repo. The app downloads them from Hugging Face and checks each file before using it.

| Model | Download | Extra download for images | Good for |
| --- | --- | --- | --- |
| [Qwen3.5 0.8B](https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF) | 533 MB | 116 MB | Fast replies, quick questions and rewriting |
| [Qwen3.5 2B](https://huggingface.co/unsloth/Qwen3.5-2B-GGUF) | 1.28 GB | 668 MB | Better answers, but slower |

The image download is optional, and the app offers it the first time you add a photo. For the 2B model, the app then shrinks the file to 362 MB.

## Build and run

You need:

- A Mac with Xcode and CMake 3.28 or newer (`brew install cmake`)
- An iPhone XS or newer, running iOS 17 or later. The project does not build for the simulator.
- An Apple account added to Xcode, for signing

1. Clone the repo with llama.cpp included:

   ```bash
   git clone --recurse-submodules https://github.com/AdityaGuhaa/iOSference.git
   cd iOSference
   ```

   If you already cloned without it, run `git submodule update --init`.

2. Build the engine. This creates `build/libengine-ios.a`, which the app links against:

   ```bash
   engine/build.sh ios
   ```

3. Open `iOSference.xcodeproj`. Under **Signing & Capabilities**, choose your own team and change the bundle identifier to one of your own.

4. Connect your iPhone, select it as the destination, and run.

5. In the app, choose a model, download it, and tap **Continue**.

## Test the engine on a Mac

You can try the engine without a phone. Download one of the `Q4_K_M.gguf` files linked above, then build the Mac tools:

```bash
engine/build.sh mac
```

Chat from the command line. The arguments are the model, the context size, and one or more messages:

```bash
build/mac/engine-cli path/to/Qwen3.5-0.8B-Q4_K_M.gguf 4096 "What is the capital of France?" "And of Japan?"
```

Run the behaviour checks. The second argument is a temporary file, which is overwritten and then deleted:

```bash
build/mac/engine-test path/to/Qwen3.5-0.8B-Q4_K_M.gguf /tmp/engine-test.state
```

Both tools use the Mac's GPU. Set `ENGINE_CPU=1` to run them on the CPU, as on an iPhone XS.

To include the image checks, add a vision file and a picture of a red circle with the word TIGER in it:

```bash
build/mac/engine-test path/to/Qwen3.5-0.8B-Q4_K_M.gguf /tmp/engine-test.state path/to/vision.gguf path/to/picture.png
```

## Layout

| Path | Contents |
| --- | --- |
| `iOSference/` | The SwiftUI app |
| `engine/` | The C++ engine, its C interface, the Mac tools and the build script |
| `vendor/llama.cpp` | llama.cpp, as a submodule pinned to a tested commit |

## How it works

- **GPU on the iPhone 12 and newer.** The app checks the GPU when it starts. The iPhone XS and 11 use the CPU, because their GPUs lack features llama.cpp needs.
- **Paused in the background.** iOS does not allow GPU work while the app is off screen, so a reply waits and carries on when you come back.
- **Two CPU threads.** The A12 has two fast cores, and more threads do not help.
- **8,192-token context.** When a chat gets close to the limit, the oldest turns are dropped from the model's memory. They stay visible in the chat.
- **Images and documents.** You can add up to three to a message. Photos are shrunk and read by the model. Only a document's text is used, and long documents are cut to the part that fits, which the chat shows.
- **Saved memory.** The model's memory of recent chats is cached, so reopening one does not mean reading it all again.

## Credits

- **[Qwen](https://huggingface.co/Qwen)** made the language models that power this app: [Qwen3.5 0.8B](https://huggingface.co/Qwen/Qwen3.5-0.8B) and [Qwen3.5 2B](https://huggingface.co/Qwen/Qwen3.5-2B), released under the Apache 2.0 license. Thank you to the Qwen team for making them openly available.
- **[Unsloth](https://huggingface.co/unsloth)** converted the models, and the 2B model's image support, to the files that the app downloads.
- **[ggml-org](https://huggingface.co/ggml-org)** converted the 0.8B model's image support.
- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** by the ggml authors runs the models on the phone, under the MIT license.

iOSference is an independent project and is not affiliated with or endorsed by any of them.

## License

Copyright © 2026 Aditya Guha. All rights reserved.

You are welcome to read the code, but you need written permission to copy, change, distribute or use it. The build steps above are for people who have that permission. This applies to every commit in this repo, including those made before the license was added. See [LICENSE](LICENSE).

llama.cpp and the models are separate work under their own licenses.

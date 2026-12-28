# iOSference

A chat app that runs a language model entirely on an iPhone, with no internet needed. It is a SwiftUI app over a small C++ engine built on [llama.cpp](https://github.com/ggml-org/llama.cpp), tuned for the A12 chip in the iPhone XS and XR.

## What you need

- A Mac with Xcode and CMake 3.28 or newer (`brew install cmake`)
- An iPhone with an A12 chip or newer, running iOS 17 or later. The project does not build for the simulator.
- An Apple account added to Xcode, for signing
- A model file (see below). **The model is not included in this repo.**

## Get the model

Download `Qwen3.5-0.8B-Q4_K_M.gguf` (about 530 MB) from [unsloth/Qwen3.5-0.8B-GGUF](https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF).

The engine's chat format and sampling settings are written for Qwen3.5. Other `.gguf` models may load but reply poorly.

## Build and run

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

5. Add the model in one of two ways:
   - Copy the `.gguf` file to the iPhone's Files app, then tap **Choose file** in iOSference.
   - Connect the iPhone to your Mac, select it in Finder, open the **Files** tab, and drag the `.gguf` file onto iOSference. Then tap **Check again** in the app.

## Test the engine on a Mac

You can try the engine without a phone. The arguments are the model, the context size, and one or more messages:

```bash
engine/build.sh mac
build/mac/engine-cli path/to/Qwen3.5-0.8B-Q4_K_M.gguf 4096 "What is the capital of France?" "And of Japan?"
```

## Measure speed on the phone

Add `--bench` to the launch arguments in the Xcode scheme and run. The app prints prompt and reply speeds for 2, 3, 4 and 6 threads to the console, then quits.

## Layout

| Path | Contents |
| --- | --- |
| `iOSference/` | The SwiftUI app |
| `engine/` | The C++ engine, its C interface, the Mac test tool and the build script |
| `vendor/llama.cpp` | llama.cpp, as a submodule pinned to a tested commit |

## How it works

- **CPU only.** The A12's GPU lacks features llama.cpp needs, so Metal is off.
- **Two threads.** The A12 has two fast cores, and the slower ones would hold them back.
- **4,096-token context.** When a conversation fills it, the oldest turns are dropped and the recent ones are replayed.

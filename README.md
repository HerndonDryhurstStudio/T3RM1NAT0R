# T3RM1NAT0R

A live audio instrument for Apple Silicon Macs by [Herndon Dryhurst Studio](https://herndondryhurst.studio). Built on [Magenta RealTime 3 and Hello A2A](https://github.com/magenta/magenta-realtime/tree/2adbefaa4d312f8f795deb201d239560e58370eb) by Google DeepMind.

Give it a sound, a line of text or a factory preset. Play into it, move the model's idea of the style away from the prompt, then hold that variation while you play. Capture a passage and cut it into eight playable pads.

## Install on macOS

This is a **source release**. The installer builds and signs the app locally. You need macOS **26.2 or later**, Apple Silicon, an internet connection and several GB of free space for the build and model. Real-time performance is demanding. Check [Magenta's hardware table](https://github.com/magenta/magenta-realtime/blob/2adbefaa4d312f8f795deb201d239560e58370eb/README.md#hardware-requirements) for the `mrt3_base` column. A recent Pro or Max chip is recommended.

1. In Terminal, run `xcode-select --install` if you don't already have Apple's Command Line Tools. Finish that installation before continuing.
2. Install Python 3.12 and Node.js 24 with npm. If you have [Homebrew](https://brew.sh), run these commands in the same Terminal window.

   ```sh
   brew install python@3.12 node@24
   export PATH="$(brew --prefix node@24)/bin:$(brew --prefix python@3.12)/bin:$PATH"
   ```

3. Download and build the app. The first build fetches and compiles native dependencies, including TensorFlow Lite, and can take several minutes.

   ```sh
   git clone https://github.com/HerndonDryhurstStudio/T3RM1NAT0R.git
   cd T3RM1NAT0R
   ./install.sh
   open "$HOME/Applications/T3RM1NAT0R.app"
   ```

4. If **Download Model** appears, select **mrt3_base** and click **Start Download**. The app downloads the model and shared resources separately from Google's model hosts. Allow about 3.5 GB for these files. Existing compatible Magenta resources can be reused. Review the [model card and usage terms](MODEL-MRT3.md) before use.

The installer uses a Python virtual environment inside `.build/`. It requires no administrator privileges. To update, quit the app, run `git pull --ff-only` and `./install.sh` in the checkout. The installer backs up an existing matching app inside `.build/native/examples/hello_a2a/` and leaves your saved sounds in place.

## First session

1. Start with headphones at low volume. Choose a factory preset, select **Demo 1** and allow a couple of seconds for the model to join. For live playing, select the input, channel and output, grant microphone access and run **Calibrate** for that device pair.
2. Turn on **Fixed style**. Try a short recording as source **A**, a text prompt or a preset. The prompt sets the style. Your live input or the demo supplies the timing.
3. Choose **Model**, open **Probe** and compare **Outlier → Nudge** with **Outlier → Far**. Click **Original** to return. Save the variation with the disk beside the prompt.
4. Press the **lightbulb** to keep the last eight seconds. Open the grid to play slices with keys **1–8**. **Space** stops pad playback.

[Read the playing guide](PLAYING.md) for contrast prompts, latent controls, MIDI, effect recall and loop capture.

## Local files and troubleshooting

- Generation runs on your Mac. The default data folder is `~/Documents/Magenta/magenta-rt-v3/`. Model downloads and resources can be shared with other Magenta apps. Custom presets, effect settings and captured audio stay outside the source checkout by default.
- If the build runs out of memory, try `T3RM1NAT0R_JOBS=2 ./install.sh`. If a dependency download fails, check your connection and rerun the installer. If you moved the checkout, rename the old `.build` directory and rebuild.
- If the model falls behind, close other GPU-heavy apps and check hardware support. Recalibrate after changing audio devices. Use wired headphones to avoid microphone feedback.
- To uninstall, quit and remove `~/Applications/T3RM1NAT0R.app`. Removing the checkout also removes build files and app backups. Keep the Magenta data folder if you use other Magenta apps or want to retain saved sounds.

## Credits and licensing

**Google DeepMind's Magenta team and contributors** created [Magenta RealTime](https://github.com/magenta/magenta-realtime), the [MRT3 model](https://huggingface.co/google/magenta-realtime-3), the Hello A2A host, the inference and calibration systems, and the factory presets and demos. The [model card](MODEL-MRT3.md#citation) gives the full research citation for *Live Music Models* (Caillon et al., 2025).

**Herndon Dryhurst Studio** developed the T3RM1NAT0R adaptation, including its interface, Warp and Probe controls, style variations, effect recall, loop capture and pads. This is an independent project. See [NOTICE](NOTICE) for provenance and artwork credits.

Code is licensed under [Apache 2.0](LICENSE). Google's unmodified MRT3 weights are downloaded separately under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Use material you have the right to use and review the model terms before sharing outputs.

The build uses [MLX](https://github.com/ml-explore/mlx), [TensorFlow Lite](https://github.com/tensorflow/tensorflow), [SentencePiece](https://github.com/google/sentencepiece), [Abseil](https://github.com/abseil/abseil-cpp), [React](https://react.dev/), [Material UI](https://mui.com/) and [Vite](https://vite.dev/). Fetched dependencies retain their respective licenses.

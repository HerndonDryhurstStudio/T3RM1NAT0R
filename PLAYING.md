# Playing T3RM1NAT0R

## Keep the timing, change the style

Play a demo, a file or a live input. Choose the roles you want the model to play. Turn on **Fixed style** to hold a prompt while the music continues to change. Turn it off to follow the input with **Mirror**.

Set **A** with text, a preset or a recording. Audio prompts use the first ten seconds in mono, repeating shorter clips. Try a short, distinctive sound. The input performance and the style prompt can be entirely different recordings.

To introduce a contrast, load a second sound as **B**. For example, play a steady beat, set A to a metal scrape and B to a clean drum kit. Keep Form near zero and move Texture slowly from negative to positive. Listen for which parts of the kit come through and which fall away.

| Control | What to listen for |
| --- | --- |
| Form | Larger rhythmic and harmonic gestures. Move left to borrow from B or right to push away. |
| Texture | Finer detail. With no B, the comparison uses a branch without a style prompt. |
| Latent | Moves A toward B on the left and away on the right, before generation. Without B, it compares A to a coarse version of itself. Zero passes the selected style codes through. |
| Bite | Adds parallel high-frequency saturation. |
| Alloy | Ring modulation tuned to three spectral peaks in A. Load audio or a saved patch with measured peaks to use it. |

**Model**, **Etch** and **Fracture** set the five controls together. Start with Model to hear the conditioning change on its own. Double-click a slider to zero it. All five support MIDI Learn.

## Explore a prompt

Choose **Probe** with a fixed prompt. For the clearest comparison, start at all 12 style levels. Each row has three distances, **Nudge**, **Push** and **Far**. Every point starts from the original A, so you can compare variations without accumulating drift.

- **Outlier** moves away from the average of the factory styles.
- **Repel** moves away from the closest distinct factory style. To choose the reference, load a prompt you want to avoid, click **Pin A**, then load your starting prompt and try Repel. The pin is independent of audio B.
- **Sideways** uses the difference between two nearby styles to explore a different direction.

The display measures cosine similarity to A in the reconstructed 768-dimensional MusicCoCa style embedding, after quantization and before the Latent slider. A lower value means a larger change in that representation. Your ears may rank the results differently. If a distinct point is unavailable, the current selection stays in place. Choose **Original** to return to A.

For a smaller surprise, click the **clover**. Get Lucky uses nearby factory and local presets as guides. Each press starts from A and holds the result. The curved arrow undoes one choice. Shift-click it to return to A.

## Save a sound or a performance

- **Disk beside the prompt** saves a Custom preset with the style codes, chosen variation, pin, contrast, role and settings. It leaves out the original audio and the running model state. You can recall the style and play something new.
- **Effects** saves the five slider values. Recall them with a different prompt or role.
- **Lightbulb** saves the preceding audio. Use the grid to choose 2, 4, 8 or 16 seconds. Shorter sessions save what is available. Capture uses elapsed time with no beat quantization.

Open the grid and choose a take, then **Input** or **Output**. Trigger a slice with **1–8** or a pad. One slice plays at a time. Adjust Start and End across slice boundaries, reverse the sound or try half or double speed. Speed changes pitch and duration together. **Space** stops playback. **Save pad** exports the edited slice as a WAV. MIDI pad triggers work while the bank is open.

The default location is `~/Documents/Magenta/magenta-rt-v3/`. Presets live in `warp_presets/` and slider settings in `warp_effects.plist`. Each take in `Warp Loops/` includes 24-bit stereo input and output WAV files plus a settings file. Pad playback is separate from those recordings. Check both audio streams and the saved prompt information before sharing a take.

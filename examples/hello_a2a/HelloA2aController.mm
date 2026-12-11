// Modified by Herndon Dryhurst Studio for T3RM1NAT0R in 2026.
#import "HelloA2aController.h"
#import "HelloA2aAudioIO.h"
#import "HelloA2aCalibration.h"
#import "HelloA2aExport.h"
#import "WarpLoops.h"
#import "WarpProbe.h"
#import "HelloA2aParams.h"
#import "MagentaAudioFile.h"
#import "MagentaOnboarding.h"
#import "MagentaSettings.h"
#import "MagentaUpdateChecker.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreMIDI/CoreMIDI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include "magenta_paths.h"
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

using hello_a2a::HelloA2aProcessor;

// Each controller owns its source encoder on the serial Warp queue. A
// process-static encoder can outlive MLX's streams during macOS shutdown.
struct WarpEncoder {
    std::unique_ptr<magentart::core::MLXEngine> engine;
    std::string loaded;
    magentart::core::MLXEngine* get(const std::string& resources) {
        if (!engine || loaded!=resources) {
            auto next=std::make_unique<magentart::core::MLXEngine>();
            if (!next->init_assets(resources.c_str(),"musiccoca")) return nullptr;
            engine=std::move(next);
            loaded=resources;
        }
        return engine.get();
    }
};

static warp::Codes luckyCodes(id values) {
    if(![values isKindOfClass:NSArray.class] || [values count]!=12)return {};
    warp::Codes result;
    for(id n in values) {
        if(![n isKindOfClass:NSNumber.class])return {};
        result.push_back([n intValue]);
    }
    return warp::validCodes(result)?result:warp::Codes{};
}
static NSArray* luckyArray(const warp::Codes& values) {
    NSMutableArray* result=[NSMutableArray array];
    for(int t:values) [result addObject:@(t)];
    return result;
}

static NSString* const kModelNameKey = @"HelloA2a_ModelName";
static NSString* const kInputDeviceKey = @"HelloA2a_InputDeviceUID";
static NSString* const kOutputDeviceKey = @"HelloA2a_OutputDeviceUID";
static NSString* const kAudioSaveDirKey = @"HelloA2a_AudioSaveDir";
/// Boolean preferences the UI owns; native only stores them.
static NSString* const kUiPrefsKey = @"HelloA2a_UiPrefs";

/// Estimated ADC/DAC and driver transport latency not included in CoreAudio's
/// reported device latency properties.
static const double kUnreportedIoLatencyMs = 25.0;

/// Ceiling for the I/O offset everywhere it is set.
static const float kMaxIoOffsetFrames = 6.0f;

/// Ranges for the params the UI shows as controls. The UI reads them from
/// `paramSpecs`, with each param's default; `applyParam` clamps to them.
/// Defaults are the Processor's initial values (`_defaultParams`).
/// Doubles, since a float step like 0.1 reaches the UI as 0.10000000149.
static const struct ParamSpec {
    A2aParamIndex index;
    double min, max, step;
} kParamSpecs[] = {
    {A2aParamLatent, -1, 1, 0.01},
    {A2aParamBite, 0, 1, 0.01},
    {A2aParamAlloy, 0, 1, 0.01},
    {A2aParamTemperature, 0.0, 3.0, 0.01},
    {A2aParamTopK, 1.0, 1024.0, 1.0},
    {A2aParamDadAlpha, 0.8, 1.0, 0.001},
    {A2aParamCfgMusicCoCa, -1.0, 4.0, 0.1},
    {A2aParamCfgAudio, 0.0, 2.0, 0.1},
    {A2aParamCfgRole, -1.0, 4.0, 0.1},
    {A2aParamLiveInputStyle, 0.0, 1.0, 0.01},
    {A2aParamCoarseStyle, -1.0, 1.0, 0.01},
    {A2aParamFineStyle, -1.0, 1.0, 0.01},
    {A2aParamCoarseFineCutoff, 0.0, 12.0, 1.0},
    {A2aParamInputGainDb, -24.0, 24.0, 0.5},
    {A2aParamOutputGainDb, -24.0, 24.0, 0.5},
    // Steps by 1 ms: a frame is 40 ms.
    {A2aParamIoOffsetFrames, 0.0, kMaxIoOffsetFrames, 1.0 / 40.0},
    {A2aParamStyleResolution, 0.0, 12.0, 1.0},
    {A2aParamLoopbackModelGain, 0.0, 1.25, 0.01},
    {A2aParamLoopbackInputGain, 0.0, 1.25, 0.01},
};

static const ParamSpec* specForParam(int index) {
    for (const auto& spec : kParamSpecs) {
        if (spec.index == index) return &spec;
    }
    return nullptr;
}

/// Each auto-increment toggle and the variant it steps.
static const struct {
    A2aParamIndex toggle;
    A2aParamIndex variant;
    int (HelloA2aProcessor::*value)() const;
} kAutoIncrement[] = {
    {
        A2aParamAutoIncrementVariant,
        A2aParamStyleVariant,
        &HelloA2aProcessor::get_style_variant,
    },
    {
        A2aParamAutoIncrementSubVariant,
        A2aParamStyleSubVariant,
        &HelloA2aProcessor::get_style_sub_variant,
    },
    {
        A2aParamAutoIncrementSubSubVariant,
        A2aParamStyleSubSubVariant,
        &HelloA2aProcessor::get_style_sub_sub_variant,
    },
};

/// The Processor clamps variants to 0–1023; auto-increment wraps past 1023.
static const int kVariantCount = 1024;
static const float kMinAutoIncrementIntervalSec = 0.1f;

/// Saved I/O offsets, keyed by `ioOffsetKey`.
static NSString* const kIoOffsetsKey = @"HelloA2a_IoOffsetsByDevices";

/// File input only lines up at this offset (found by testing), so it's fixed
/// while the input is a file.
static const float kFileInputIoOffsetFrames = 6.0f;

/// Params saved across launches, keyed for `MagentaSettings`. Shared params
/// reuse MRT2's key names; each app saves under its own prefix.
static NSDictionary<NSNumber*, NSString*>* persistedParamKeys() {
    static NSDictionary* keys = @{
        @(A2aParamInputChannelMode): @"inputchannelmode",
        @(A2aParamSilenceCountdownSec): @"silencecountdownsec",
        @(A2aParamMirrorMode): @"mirrormode",
        @(A2aParamStyleLinked): @"stylelinked",
    };
    return keys;
}

/// `A2aParamMirrorMode` values. Improved needs a model with logit guidance;
/// without one Mirror falls back to Classic.
static const int kMirrorModeClassic = 0;
static const int kMirrorModeImproved = 1;

/// Role names, in bit order for kTargetRoleForMask.
static NSArray<NSString*>* roleNames() {
    return @[@"bass", @"drums", @"other"];
}

/// TargetRole is one value per combination of roles, not a bitmask: -1 none,
/// 0 bass, 1 drums, 2 other, 3 bass+drums, 4 bass+other, 5 drums+other,
/// 6 all. Indexed by a mask of bass 1, drums 2, other 4.
static const int kTargetRoleForMask[8] = {-1, 0, 1, 3, 2, 4, 5, 6};

/// Unknown names are ignored.
static int targetRoleForRoles(NSArray* roles) {
    NSArray<NSString*>* names = roleNames();
    int mask = 0;
    for (id role in roles) {
        NSUInteger i = [role isKindOfClass:[NSString class]] ? [names indexOfObject:role] : NSNotFound;
        if (i != NSNotFound) mask |= 1 << i;
    }
    return kTargetRoleForMask[mask];
}

static NSArray<NSString*>* rolesForTargetRole(int value) {
    NSArray<NSString*>* names = roleNames();
    for (int mask = 0; mask < 8; ++mask) {
        if (kTargetRoleForMask[mask] != value) continue;
        NSMutableArray* roles = [NSMutableArray array];
        for (NSUInteger i = 0; i < names.count; ++i) {
            if (mask & (1 << i)) [roles addObject:names[i]];
        }
        return roles;
    }
    return @[];
}

/// A preset without a `roles` field implies every role.
static NSArray<NSString*>* presetRoles(NSDictionary* preset) {
    NSArray* roles = preset[@"roles"];
    return rolesForTargetRole(targetRoleForRoles([roles isKindOfClass:[NSArray class]] ? roles : roleNames()));
}

// ─── Model config from metadata ──────────────────────────────────────────────

/// Reads the `__metadata__` block of a safetensors header without loading any
/// tensors: 8-byte little-endian header length, then a JSON object.
static NSDictionary<NSString*, NSString*>* readSafetensorsMetadata(const std::string& path) {
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return nil;
    uint64_t headerLen = 0;
    NSDictionary* metadata = nil;
    if (std::fread(&headerLen, sizeof(headerLen), 1, f) == 1 && headerLen > 0 && headerLen < (64u << 20)) {
        std::vector<char> header(headerLen);
        if (std::fread(header.data(), 1, headerLen, f) == headerLen) {
            NSData* data = [NSData dataWithBytesNoCopy:header.data() length:headerLen freeWhenDone:NO];
            NSDictionary* json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            id meta = [json isKindOfClass:[NSDictionary class]] ? json[@"__metadata__"] : nil;
            if ([meta isKindOfClass:[NSDictionary class]]) metadata = meta;
        }
    }
    std::fclose(f);
    return metadata;
}

/// Fills the model-dependent fields of `config` from the model's exported
/// signature. Models without signature metadata keep the existing values.
static void applyModelMetadata(const std::string& modelDir, HelloA2aProcessor::Config& config) {
    std::string mlxfn = magentart::paths::find_mlxfn_in_dir(modelDir);
    if (mlxfn.empty()) return;
    std::string statePath = mlxfn.substr(0, mlxfn.size() - std::strlen(".mlxfn")) + "_state.safetensors";

    NSDictionary<NSString*, NSString*>* meta = readSafetensorsMetadata(statePath);
    NSString* negs = meta[@"signature_num_negative_inputs"];
    NSString* scales = meta[@"signature_num_float_scales"];
    if (!negs || !scales) {
        NSLog(@"[hello_a2a] No signature metadata in %s; using default model config.", statePath.c_str());
        return;
    }

    int numNegs = negs.intValue;
    int numScales = scales.intValue;
    config.has_cfg = numNegs > 0;
    config.distilled = numNegs == 0 && numScales > 0;
    config.dad_alpha = [meta[@"signature_has_dad_alpha"] isEqualToString:@"true"];
    config.role_conditioning = [meta[@"signature_cond_size"] intValue] > 20;
    if (![meta[@"output_tokens"] isEqualToString:@"true"]) {
        config.loopback_tokens = false;
    }
}

// ─── Controller ──────────────────────────────────────────────────────────────

@implementation HelloA2aController {
    HelloA2aProcessor* _processor;
    HelloA2aProcessor::Config _config;
    HelloA2aLaunchOptions _launch;
    /// The command-line model, listed for this run only.
    NSString* _launchModelName;
    HelloA2aAudioIO* _audioIO;
    BOOL _sendingInputLevels;
    HelloA2aCalibration* _calibration;
    NSString* _modelName;
    NSString* _lastError;
    // Errors the app stays stuck on until fixed, keyed by kind (`model`,
    // `inputFile`, `audioDevice`). Each clears when its thing next succeeds.
    NSMutableDictionary<NSString*, NSString*>* _errors;
    NSDictionary* _currentPrompt;
    NSDictionary* _warpReference;
    NSDictionary* _probePin;
    NSArray* _warpModes;
    NSString* _warpSource;
    dispatch_queue_t _warpQueue;
    WarpEncoder _warpEncoder;
    NSUInteger _loadA, _loadB;
    NSUInteger _luckyTicket;
    BOOL _luckyBusy;
    NSString* _luckyError;
    NSMutableArray<NSDictionary*>* _luckyHistory;
    NSMutableArray<NSDictionary*>* _luckyRecent;
    BOOL _busyA, _busyB;
    NSString* _warpError;
    NSArray* _loops;
    AVAudioPlayer* _padPlayer;
    NSString* _padPath;
    NSData* _padData;
    BOOL _savingLoop;
    NSString* _loopError;
    NSArray* _effects;
    NSString* _effectsError;
    // The bundled demo loop in use as the input file (1-based), or 0.
    NSInteger _demo;
    BOOL _isPlaying;
    BOOL _isLoading;
    BOOL _isInitialized;
    // Set between `startCalibration` and the completion of its pre-calibration
    // model reset, so `isCalibrating` holds throughout and `cancelCalibration`
    // during priming aborts the pending start.
    BOOL _calibrationPending;
    // The I/O offset is the device-latency estimate, not one the user set or
    // calibrated for the current devices.
    BOOL _ioOffsetEstimated;
    NSString* _loadedIoOffsetKey;
    NSDictionary* _lastSlowState;
    NSDictionary* _defaultParams;
    /// The last non-empty roles, which Auto restores when toggled off.
    NSArray<NSString*>* _lastRoles;
    // Mirror drives Live Input Style (Classic, batch=1) or Coarse and Fine
    // Style together (Improved, batch=2), never both: whichever isn't in use
    // is parked at neutral and its value kept here for switching back.
    int _mirrorMode;
    BOOL _styleLinked;
    // Whether the last loaded model has logit guidance. Assumed until a model
    // loads, so Improved shows from launch instead of flipping in.
    BOOL _guidanceAvailable;
    BOOL _mirrorGuided;
    float _classicMirror;
    float _savedCoarseStyle;
    float _savedFineStyle;
    // Output starts silenced after every restart and is enabled once
    // `_silenceCountdownSec` of playing time has passed (0 = right away).
    // `_silenceRemaining` is negative when no countdown is running.
    float _silenceCountdownSec;
    double _silenceRemaining;
    // Until the countdown first ticks, changing its length applies to it.
    BOOL _silenceCountdownStarted;
    NSTimeInterval _lastTickTime;
    // The `kAutoIncrement` toggles that are on; their variants step every
    // `_autoIncrementIntervalSec`.
    NSMutableSet<NSNumber*>* _autoIncrementOn;
    float _autoIncrementIntervalSec;
    double _autoIncrementElapsed;
    MIDIClientRef _midiClient;
    MIDIPortRef _midiInputPort;
    AVAudioPlayer* _previewPlayer;
    NSString* _previewingPresetId;
    NSArray<NSDictionary*>* _factoryPresetGroups;
    MagentaOnboarding* _onboarding;
    // Held while real-time audio inference is playing so macOS doesn't engage
    // App Nap or coalesce timers when the window is occluded or unfocused.
    id<NSObject> _appNapActivity;
}

- (instancetype)initWithProcessor:(HelloA2aProcessor*)processor
                    launchOptions:(const HelloA2aLaunchOptions&)launchOptions {
    if (self = [super initWithNibName:nil bundle:nil]) {
        self.initialViewSize = NSMakeSize(1200, 750);
        self.appKeyPrefix = @"MRT3Warp";
        _warpQueue = dispatch_queue_create("studio.mrt3warp.sources", DISPATCH_QUEUE_SERIAL);
        self.uiDirectoryName = @"ui";
        self.devServerPort = 0;

        _processor = processor;
        _loops=[self readLoops];
        _effects=[NSArray arrayWithContentsOfFile:[self effectsPath]] ?: @[];
        _launch = launchOptions;
        _silenceCountdownSec = 2.0f;
        _silenceRemaining = -1.0;
        _errors = [NSMutableDictionary dictionary];
        _autoIncrementOn = [NSMutableSet set];
        _autoIncrementIntervalSec = 1.0f;
        NSString* customResources = [[NSUserDefaults standardUserDefaults] stringForKey:@"MagentaRT_CustomResourcesPath"];
        [self useResourcesAt:customResources ?: [NSString stringWithUTF8String:magentart::paths::get_resources_dir().c_str()]];
        _processor->paused().store(true);
        _audioIO = [[HelloA2aAudioIO alloc] initWithProcessor:processor];
        [self restoreAudioDevices];
        [self loadIoOffset];
        _calibration = [[HelloA2aCalibration alloc] initWithProcessor:processor audioIO:_audioIO];
        [self setupCallbacks];
        [self setupOnboarding];
        [self setupMidi];
        _mirrorMode = kMirrorModeImproved;
        _guidanceAvailable = YES;
        // Taken before saved values are applied, so the Processor's own
        // initial values are the single source of defaults.
        _defaultParams = [self paramsState];
        _classicMirror = _processor->live_input_style().load();
        _savedCoarseStyle = _processor->coarse_style().load();
        _savedFineStyle = _processor->fine_style().load();
        [self restoreSavedParams];
        [self updateMirrorGuidance];
        [self applyLaunchOptions];
        [self restoreAudioDevices];
        NSError* audioErr = nil;
        BOOL audioOK = [_audioIO setupWithError:&audioErr];
        [self setError:audioOK ? nil : [self audioDeviceError:audioErr] kind:@"audioDevice"];
        [self loadIoOffset];
        // The Processor starts silenced; the countdown, if on, re-silences
        // and decides when output enables.
        _processor->force_silence().store(false);
        [self startSilenceCountdown];
    }
    return self;
}

/// Command-line settings go through the same paths as their UI controls, so
/// they're saved exactly as if set there. The model loads once the UI is up.
- (void)applyLaunchOptions {
    const HelloA2aLaunchOptions& o = _launch;
    if (o.temperature) [self applyParam:A2aParamTemperature value:*o.temperature];
    if (o.top_k) [self applyParam:A2aParamTopK value:*o.top_k];
    if (o.cfg_musiccoca) [self applyParam:A2aParamCfgMusicCoCa value:*o.cfg_musiccoca];
    if (o.cfg_audio) [self applyParam:A2aParamCfgAudio value:*o.cfg_audio];
    if (o.io_offset_frames) [self applyParam:A2aParamIoOffsetFrames value:*o.io_offset_frames];
    if (o.virtual_capacity) _config.virtual_capacity = *o.virtual_capacity;
    if (o.loopback_gain) _config.loopback_gain = *o.loopback_gain;
    if (o.loopback_tokens) _config.loopback_tokens = *o.loopback_tokens;
    if (!o.input_file.empty()) _config.input_file_path = o.input_file;
    if (!o.audio_encoder_path.empty()) _config.audio_encoder_path = o.audio_encoder_path;
    if (!o.model_dir.empty()) {
        _launchModelName = [NSString stringWithUTF8String:o.model_dir.c_str()].lastPathComponent;
    }
}

/// `--cfg`, `--distilled` and `--dad_alpha` win over every model's metadata.
- (void)applyModelOverrides {
    if (_launch.cfg) _config.has_cfg = *_launch.cfg;
    if (_launch.distilled) _config.distilled = *_launch.distilled;
    if (_launch.dad_alpha) _config.dad_alpha = *_launch.dad_alpha;
}

/// Estimates a starting I/O offset from CoreAudio's reported device latencies
/// plus `kUnreportedIoLatencyMs` for unreported ADC/DAC delay.
- (float)defaultIoOffsetFrames {
    if ([self isFileInput]) return kFileInputIoOffsetFrames;
    const int pinSamples = _config.virtual_capacity - HelloA2aProcessor::kFrameSamples;
    double pipelineMs = (double)pinSamples / 48.0;
    double rtlMs = _audioIO.inLatencyMs + _audioIO.outLatencyMs + kUnreportedIoLatencyMs;
    double totalMs = pipelineMs + rtlMs;
    double offset = (double)HelloA2aProcessor::kLiveBudgetFrames - totalMs / 40.0;
    return (float)std::clamp(std::round(offset * 100.0) / 100.0, 0.0, (double)kMaxIoOffsetFrames);
}

- (BOOL)isFileInput {
    return !_config.input_file_path.empty();
}

/// Which saved offset applies. An input file counts as its own input.
- (NSString*)ioOffsetKey {
    NSString* input = [self isFileInput] ? @"file" : [_audioIO currentDeviceUID:YES];
    NSString* output = [_audioIO currentDeviceUID:NO];
    return [NSString stringWithFormat:@"%@|%@", input ?: @"", output ?: @""];
}

/// The offset saved for the current input and output, else the estimate.
/// The estimate isn't saved, so it keeps tracking the devices.
- (void)loadIoOffset {
    _loadedIoOffsetKey = [self ioOffsetKey];
    NSNumber* saved = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kIoOffsetsKey][_loadedIoOffsetKey];
    if (saved) {
        _processor->io_offset_frames().store(saved.floatValue);
        _ioOffsetEstimated = NO;
        return;
    }
    [_audioIO updateHardwareLatency];
    _processor->io_offset_frames().store([self defaultIoOffsetFrames]);
    // An input file uses a fixed offset, not an estimate.
    _ioOffsetEstimated = ![self isFileInput];
}

/// Loads the offset after a device change and sends `ioOffsetRecalled` when
/// the new pair has a saved offset. `uiDidBecomeReady` sends it for startup;
/// other loads (restarts, input file changes) recall silently.
- (void)loadIoOffsetForDeviceChange {
    NSString* previousKey = _loadedIoOffsetKey;
    [self loadIoOffset];
    if (!_ioOffsetEstimated && ![self isFileInput] && ![_loadedIoOffsetKey isEqualToString:previousKey]) {
        [self sendEvent:@"ioOffsetRecalled" value:@(_processor->io_offset_frames().load())];
    }
}

- (void)saveIoOffset:(float)value {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* offsets = [[defaults dictionaryForKey:kIoOffsetsKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    offsets[[self ioOffsetKey]] = @(value);
    [defaults setObject:offsets forKey:kIoOffsetsKey];
    _ioOffsetEstimated = NO;
}

/// Sets or, with nil, clears a blocking error. The UI shows it on the control
/// for `kind` until it clears.
- (void)setError:(NSString*)message kind:(NSString*)kind {
    if (message) _lastError = message;
    _errors[kind] = message;
}

/// A transient failure. Sent as an event, not state: the UI shows it briefly.
- (void)reportError:(NSString*)message kind:(NSString*)kind {
    _lastError = message;
    [self sendEvent:@"error" value:@{@"kind": kind, @"message": message}];
}

- (NSString*)audioDeviceError:(NSError*)error {
    return [NSString stringWithFormat:@"Couldn't start audio: %@", error.localizedDescription];
}

/// Sets and saves the estimate from the current device latencies.
- (void)applyEstimatedOffset {
    [_audioIO updateHardwareLatency];
    [self applyParam:A2aParamIoOffsetFrames value:[self defaultIoOffsetFrames]];
}

/// The Processor never resets its params, so restoring once at startup holds
/// across model changes and restarts.
- (void)restoreSavedParams {
    [persistedParamKeys() enumerateKeysAndObjectsUsingBlock:^(NSNumber* index, NSString* key, BOOL*) {
        NSNumber* saved = [MagentaSettings savedParamValueForKey:key prefix:self.appKeyPrefix];
        if (saved) [self applyParam:index.intValue value:saved.floatValue];
    }];
}

/// Everything in the UI's Generation section, advanced options included.
/// Roles go back to the loaded preset's, since presets prescribe them.
- (void)resetGenerationParams {
    for (NSNumber* index in @[
        @(A2aParamLatent),
        @(A2aParamBite), @(A2aParamAlloy),
        @(A2aParamTemperature), @(A2aParamTopK), @(A2aParamCfgMusicCoCa),
        @(A2aParamCfgAudio), @(A2aParamDadAlpha), @(A2aParamCfgRole),
        @(A2aParamLiveInputStyle), @(A2aParamStyleResolution),
        @(A2aParamCoarseStyle), @(A2aParamFineStyle), @(A2aParamCoarseFineCutoff),
        @(A2aParamStyleVariant), @(A2aParamStyleSubVariant), @(A2aParamStyleSubSubVariant),
    ]) {
        [self applyParam:index.intValue value:[_defaultParams[index.stringValue] floatValue]];
    }
    _classicMirror = [_defaultParams[@(A2aParamLiveInputStyle).stringValue] floatValue];
    _savedCoarseStyle = [_defaultParams[@(A2aParamCoarseStyle).stringValue] floatValue];
    _savedFineStyle = [_defaultParams[@(A2aParamFineStyle).stringValue] floatValue];
    [self parkUnusedMirrorParams];
    NSArray* roles = _currentPrompt[@"roles"];
    [self applyParam:A2aParamTargetRole
               value:roles ? targetRoleForRoles(roles)
                           : [_defaultParams[@(A2aParamTargetRole).stringValue] floatValue]];
}

/// Every new prompt starts with no style tweaks.
- (void)resetStyleTweaks {
    [self applyParam:A2aParamStyleVariant value:0];
    [self applyParam:A2aParamStyleSubVariant value:0];
    [self applyParam:A2aParamStyleSubSubVariant value:0];
}

// ─── Mirror ──────────────────────────────────────────────────────────────────

/// Applies `_mirrorMode` given the model's capability. On a switch, the params
/// Mirror stops using are saved, and the ones it starts using get theirs back.
- (void)updateMirrorGuidance {
    HelloA2aProcessor* p = _processor;
    BOOL guided = (_processor->warpPatch.fixed.load() || _mirrorMode == kMirrorModeImproved) && _guidanceAvailable;
    p->logit_guidance_enabled().store(guided);
    if (guided != _mirrorGuided) {
        _mirrorGuided = guided;
        if (guided) {
            _classicMirror = p->live_input_style().load();
            p->coarse_style().store(_savedCoarseStyle);
            p->fine_style().store(_savedFineStyle);
        } else {
            _savedCoarseStyle = p->coarse_style().load();
            _savedFineStyle = p->fine_style().load();
            p->live_input_style().store(_classicMirror);
        }
    }
    [self parkUnusedMirrorParams];
}

- (void)parkUnusedMirrorParams {
    HelloA2aProcessor* p = _processor;
    if (_mirrorGuided) {
        p->live_input_style().store(0.0f);
    } else {
        p->coarse_style().store(0.0f);
        p->fine_style().store(0.0f);
    }
}

/// 0 follows the prompt, 1 mirrors the input.
- (void)setMirror:(float)position {
    position = std::clamp(position, 0.0f, 1.0f);
    if (_mirrorGuided) {
        float style = 2.0f * position - 1.0f;
        [self setCoarseStyle:style fineStyle:style];
    } else {
        [self applyParam:A2aParamLiveInputStyle value:position];
    }
}

/// While Mirror is Classic these are only saved, for when it's Improved.
- (void)setCoarseStyle:(float)coarse fineStyle:(float)fine {
    coarse = std::clamp(coarse, -1.0f, 1.0f);
    fine = std::clamp(fine, -1.0f, 1.0f);
    if (_mirrorGuided) {
        [self applyParam:A2aParamCoarseStyle value:coarse];
        [self applyParam:A2aParamFineStyle value:fine];
    } else {
        _savedCoarseStyle = coarse;
        _savedFineStyle = fine;
    }
}

- (float)coarseStyle {
    return _mirrorGuided ? _processor->coarse_style().load() : _savedCoarseStyle;
}

- (float)fineStyle {
    return _mirrorGuided ? _processor->fine_style().load() : _savedFineStyle;
}

/// Sets Coarse or Fine Style, or both while they're linked.
- (void)setStyle:(A2aParamIndex)index value:(float)value {
    if (_styleLinked) {
        [self setCoarseStyle:value fineStyle:value];
    } else if (index == A2aParamCoarseStyle) {
        [self setCoarseStyle:value fineStyle:[self fineStyle]];
    } else {
        [self setCoarseStyle:[self coarseStyle] fineStyle:value];
    }
}

- (void)dealloc {
    if (_appNapActivity) {
        [[NSProcessInfo processInfo] endActivity:_appNapActivity];
        _appNapActivity = nil;
    }
    if (_midiInputPort) MIDIPortDispose(_midiInputPort);
    if (_midiClient) MIDIClientDispose(_midiClient);
}

- (void)shutdown {
    [self setAppNapDisabled:NO];
    [self stopPreview];
    [self stopPads];
    [_audioIO stop];
    _processor->stop();
    ++_luckyTicket;
    ++_loadA;
    ++_loadB;
    dispatch_sync(_warpQueue, ^{ self->_warpEncoder.engine.reset(); });
}

- (void)setupCallbacks {
    __weak HelloA2aController* weakSelf = self;

    _audioIO.devicesChangedHandler = ^{
        HelloA2aController* strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf routePreviewToCurrentOutputDevice];
        [strongSelf loadIoOffsetForDeviceChange];
        [strongSelf sendDevices];
        [strongSelf sendSlowState];
    };

    _processor->set_ui_update_callback([weakSelf](float rawInPeakL, float rawInPeakR,
                                                  float modelInPeakL, float modelInPeakR,
                                                  float outPeakL, float outPeakR, float frameMs,
                                                  const float* waveIn, const float* waveOut) {
        // The bins point into the inference loop's stack; copy before hopping threads.
        constexpr int n = 2 * HelloA2aProcessor::kWaveformBins;
        NSMutableArray* waveInArr = [NSMutableArray arrayWithCapacity:n];
        NSMutableArray* waveOutArr = [NSMutableArray arrayWithCapacity:n];
        for (int i = 0; i < n; ++i) {
            [waveInArr addObject:@(waveIn[i])];
            [waveOutArr addObject:@(waveOut[i])];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf sendFrameWithPeaks:@[@(rawInPeakL), @(rawInPeakR),
                                           @(modelInPeakL), @(modelInPeakR),
                                           @(outPeakL), @(outPeakR)]
                                 frameMs:frameMs
                                  waveIn:waveInArr
                                 waveOut:waveOutArr];
        });
    });

    _calibration.logHandler = ^(NSString* message, NSString* level) {
        [weakSelf sendEvent:@"calibrationLog" value:@{
            @"timestamp": @((long long)([[NSDate date] timeIntervalSince1970] * 1000)),
            @"level": level,
            @"message": message
        }];
    };
    _calibration.progressHandler = ^(float progress, NSString* status) {
        [weakSelf sendStateUpdate:@{@"calibrationProgress": @{@"progress": @(progress), @"status": status}}];
    };
    _calibration.completionHandler = ^(NSDictionary* result) {
        HelloA2aController* strongSelf = weakSelf;
        if (!strongSelf) return;
        NSNumber* offset = result[@"suggestedOffsetFrames"];
        if ([result[@"success"] boolValue] && offset) {
            [strongSelf applyParam:A2aParamIoOffsetFrames value:std::round(offset.floatValue * 100.0f) / 100.0f];
        }
        [strongSelf resetModelThen:nil];
        [strongSelf sendStateUpdate:@{@"calibrationResult": result}];
    };
    _calibration.offsetHandler = ^(float offsetFrames) {
        [weakSelf applyParam:A2aParamIoOffsetFrames value:offsetFrames];
    };
}

- (void)setupOnboarding {
    __weak HelloA2aController* weakSelf = self;
    _onboarding = [[MagentaOnboarding alloc] initWithApp:MagentaDownloaderAppA2a sendState:^(NSDictionary* state) {
        [weakSelf sendStateUpdate:state];
    }];
    // The Processor loads resources when it initializes, which selecting a
    // model does.
    _onboarding.loadResources = ^BOOL(NSString* resourcesPath) {
        [weakSelf useResourcesAt:resourcesPath];
        return YES;
    };
    _onboarding.selectModel = ^(NSString* name) {
        [weakSelf selectModel:name];
    };
}

/// `--audio_encoder_path` wins over the folder's encoder.
- (void)useResourcesAt:(NSString*)resourcesPath {
    _config.resources_dir = resourcesPath.UTF8String;
    if (_launch.audio_encoder_path.empty()) {
        _config.audio_encoder_path = _config.resources_dir + "/spectrostream/spectrostream_encoder_step.mlxfn";
    }
}

// ─── State push ──────────────────────────────────────────────────────────────

/// Frame-locked data, sent once per inference frame. The UI's waveform
/// counts these pushes as time, so it relies on exactly one per frame.
/// Frames from priming during a restart are dropped: they're silent, and
/// arrive faster than real time, which the timeline would draw as a jump.
/// They're queued ahead of the restart's completion, so `_isLoading` still
/// holds when they get here.
- (void)sendFrameWithPeaks:(NSArray<NSNumber*>*)peaks
                   frameMs:(float)frameMs
                    waveIn:(NSArray<NSNumber*>*)waveIn
                   waveOut:(NSArray<NSNumber*>*)waveOut {
    if (_isLoading) return;
    _sendingInputLevels = YES;
    [self sendStateUpdate:@{@"inputLevels": @{@"peakL": peaks[2], @"peakR": peaks[3]}}];
    const auto& m = _processor->metrics();
    [self sendEvent:@"frame" value:@{
        @"rawInPeakL": peaks[0], @"rawInPeakR": peaks[1],
        @"modelInPeakL": peaks[2], @"modelInPeakR": peaks[3],
        @"outPeakL": peaks[4], @"outPeakR": peaks[5],
        @"waveIn": waveIn, @"waveOut": waveOut,
        @"frameMs": @(frameMs),
        @"micBacklogMs": @(m.mic_backlog_ms.load()),
        @"outQueueMs": @(m.out_queue_ms.load()),
        @"resyncEvents": @(m.resync_events.load()),
        @"staleSteps": @(m.stale_steps.load()),
        @"busyMs": @(m.busy_ms.load()),
        @"liveStyleAgeFrames": @(m.live_style_age_frames.load()),
    }];
}

/// `kParamSpecs` with each param's default, keyed like `paramsState`.
- (NSDictionary*)paramSpecsState {
    NSMutableDictionary* specs = [NSMutableDictionary dictionary];
    for (const auto& spec : kParamSpecs) {
        NSString* key = @(spec.index).stringValue;
        specs[key] = @{
            @"min": @(spec.min),
            @"max": @(spec.max),
            @"step": @(spec.step),
            @"default": _defaultParams[key] ?: @(spec.min),
        };
    }
    return specs;
}

- (NSDictionary*)paramsState {
    HelloA2aProcessor* p = _processor;
    return @{
        @(A2aParamLatent).stringValue: @(p->warpPatch.latent.load()),
        @(A2aParamBite).stringValue: @(p->warpPatch.bite.load()),
        @(A2aParamAlloy).stringValue: @(p->warpPatch.alloy.load()),
        @(A2aParamWarpFixed).stringValue: @(p->warpPatch.fixed.load()),
        @(A2aParamTemperature).stringValue: @(p->temperature().load()),
        @(A2aParamTopK).stringValue: @(p->top_k().load()),
        @(A2aParamCfgMusicCoCa).stringValue: @(p->cfg_musiccoca().load()),
        @(A2aParamCfgAudio).stringValue: @(p->cfg_audio().load()),
        @(A2aParamCfgRole).stringValue: @(p->cfg_role().load()),
        @(A2aParamIoOffsetFrames).stringValue: @(p->io_offset_frames().load()),
        @(A2aParamLoopback).stringValue: @(p->loopback().load() ? 1 : 0),
        @(A2aParamLoopbackModelGain).stringValue: @(p->loopback_model_gain().load()),
        @(A2aParamInputChannelMode).stringValue: @(p->input_channel_mode().load()),
        @(A2aParamLoopbackInputGain).stringValue: @(p->loopback_input_gain().load()),
        @(A2aParamDadAlpha).stringValue: @(p->dad_alpha().load()),
        @(A2aParamTargetRole).stringValue: @(p->target_role().load()),
        @(A2aParamForceSilence).stringValue: @(p->force_silence().load() ? 1 : 0),
        @(A2aParamStyleVariant).stringValue: @(p->get_style_variant()),
        @(A2aParamStyleSubVariant).stringValue: @(p->get_style_sub_variant()),
        @(A2aParamStyleSubSubVariant).stringValue: @(p->get_style_sub_sub_variant()),
        @(A2aParamStyleResolution).stringValue: @(p->get_style_resolution()),
        @(A2aParamVolume).stringValue: @(p->volume().load()),
        @(A2aParamUseMusicCoCaMapper).stringValue: @(p->get_use_musiccoca_mapper() ? 1 : 0),
        @(A2aParamSilenceCountdownSec).stringValue: @(_silenceCountdownSec),
        @(A2aParamInputGainDb).stringValue: @(p->input_gain_db().load()),
        @(A2aParamOutputGainDb).stringValue: @(p->output_gain_db().load()),
        @(A2aParamAutoIncrementVariant).stringValue: @([_autoIncrementOn containsObject:@(A2aParamAutoIncrementVariant)] ? 1 : 0),
        @(A2aParamAutoIncrementSubVariant).stringValue: @([_autoIncrementOn containsObject:@(A2aParamAutoIncrementSubVariant)] ? 1 : 0),
        @(A2aParamAutoIncrementSubSubVariant).stringValue: @([_autoIncrementOn containsObject:@(A2aParamAutoIncrementSubSubVariant)] ? 1 : 0),
        @(A2aParamAutoIncrementIntervalSec).stringValue: @(_autoIncrementIntervalSec),
        @(A2aParamLiveInputStyle).stringValue: @(p->live_input_style().load()),
        @(A2aParamCoarseStyle).stringValue: @(p->coarse_style().load()),
        @(A2aParamFineStyle).stringValue: @(p->fine_style().load()),
        @(A2aParamCoarseFineCutoff).stringValue: @(p->coarse_fine_cutoff().load()),
        @(A2aParamMirrorObeysRole).stringValue: @(p->mirror_obeys_role().load() ? 1 : 0),
        @(A2aParamMirrorMode).stringValue: @(_mirrorMode),
        @(A2aParamStyleLinked).stringValue: @(_styleLinked ? 1 : 0),
    };
}

/// Slow-changing state, polled on the host's 25 Hz tick and sent only when it changes.
- (NSDictionary*)slowState {
    HelloA2aProcessor* p = _processor;
    BOOL loaded = !_config.model_dir.empty() && p->is_running();

    std::vector<int> mulan, mulanModel;
    if (loaded) p->get_current_mulan_tokens(mulan, mulanModel);
    NSMutableArray* mulanArr = [NSMutableArray array];
    for (int t : mulan) [mulanArr addObject:@(t)];
    NSMutableArray* mulanModelArr = [NSMutableArray array];
    for (int t : mulanModel) [mulanModelArr addObject:@(t)];

    return @{
        @"params": [self paramsState],
        @"isPlaying": @(_isPlaying),
        @"isLoading": @(_isLoading),
        @"mirrorGuided": @(_mirrorGuided),
        @"luckyName":_luckyHistory.lastObject[@"name"] ?: @"",
        @"probeIndex":_luckyHistory.lastObject[@"probe"] ?: @0,
        @"probeSimilarity":_luckyHistory.lastObject[@"similarity"] ?: @1,
        @"probeResolution":_luckyHistory.lastObject[@"resolution"] ?: @0,
        @"probePin":_probePin[@"name"] ?: @"",
        @"luckyBusy":@(_luckyBusy),
        @"luckyError":_luckyError ?: @"",
        @"warpSource": _warpSource ?: @"",
        @"warpB": _warpReference[@"name"] ?: @"",
        @"warpModes": _warpModes ?: @[],
        @"warpError": _warpError ?: @"",
        @"latentStatus": @(p->warpPatch.latentStatus.load()),
        @"loops":_loops ?: @[], @"savingLoop":@(_savingLoop),
        @"loopError":_loopError ?: @"", @"padPlaying":@(_padPlayer.isPlaying),
        @"effects": _effects ?: @[],
        @"effectsError": _effectsError ?: @"",
        @"warpBusyA": @(_busyA),
        @"warpBusyB": @(_busyB),
        @"isCalibrating": @(_calibrationPending || _calibration.isCalibrating),
        @"ioOffsetEstimated": @(_ioOffsetEstimated),
        @"previewingPreset": _previewPlayer.isPlaying ? _previewingPresetId : [NSNull null],
        @"encoderStatus": @(loaded ? p->get_text_encoder_status() : 0),
        @"mulanTokens": mulanArr,
        @"mulanModelTokens": mulanModelArr,
        @"settings": @{
            @"modelName": _modelName ?: @"",
            @"inputFile": [NSString stringWithUTF8String:_config.input_file_path.c_str()],
            @"demo": _demo > 0 ? @(_demo) : [NSNull null],
            @"virtualCapacity": @(_config.virtual_capacity),
            @"loopbackGain": @(_config.loopback_gain),
            @"loopbackTokens": @(_config.loopback_tokens),
            @"bufferSize": @([_audioIO bufferSize]),
        },
        @"capabilities": @{
            @"hasCfg": @(loaded && p->has_cfg()),
            @"hasDadAlpha": @(loaded && p->has_dad_alpha()),
            @"roleConditioning": @(loaded && p->config().role_conditioning),
            @"supportsTokenOutput": @(loaded && p->supports_token_output()),
            @"tokenLoopbackActive": @(loaded && p->is_token_loopback_active()),
            @"logitGuidance": @(loaded && p->has_logit_guidance()),
        },
        @"latency": @{
            @"inLatencyMs": @(_audioIO.inLatencyMs),
            @"outLatencyMs": @(_audioIO.outLatencyMs),
        },
        @"error": _lastError ?: @"",
        @"errors": [_errors copy],
        @"currentPrompt": _currentPrompt ?: [NSNull null],
        @"silenceCountdown": _silenceRemaining >= 0.0 ? @((int)std::ceil(_silenceRemaining)) : [NSNull null],
        @"silenceCountdownStarted": @(_silenceCountdownStarted),
        @"roles": rolesForTargetRole(p->target_role().load()),
        @"presetSaveable": @(loaded && [self presetSaveable]),
        @"exportSeconds": @(p->export_seconds()),
        @"canSave": @(p->has_export()),
    };
}

/// Silence lifts after `_silenceCountdownSec` of playing time, so the
/// countdown holds while stopped or loading.
- (void)advanceSilenceCountdown:(double)elapsed {
    if (_silenceRemaining < 0.0 || !_isPlaying || _isLoading) return;
    _silenceCountdownStarted = YES;
    _silenceRemaining -= elapsed;
    if (_silenceRemaining <= 0.0) {
        _silenceRemaining = -1.0;
        _processor->force_silence().store(false);
    }
}

/// Steps each variant with auto-increment on, every `_autoIncrementIntervalSec`.
- (void)advanceAutoIncrement:(double)elapsed {
    if (_processor->warpPatch.fixed.load() || _autoIncrementOn.count == 0) {
        _autoIncrementElapsed = 0.0;
        return;
    }
    _autoIncrementElapsed += elapsed;
    if (_autoIncrementElapsed < _autoIncrementIntervalSec) return;
    _autoIncrementElapsed = 0.0;
    for (const auto& a : kAutoIncrement) {
        if (![_autoIncrementOn containsObject:@(a.toggle)]) continue;
        int next = ((_processor->*a.value)() + 1) % kVariantCount;
        [self applyParam:a.variant value:next];
    }
}

/// Called when the model returns to its base state (launch, Reset, model
/// change). A zero-length countdown is armed with output on, so its length
/// can still be changed before playing.
- (void)startSilenceCountdown {
    _silenceRemaining = _silenceCountdownSec;
    _silenceCountdownStarted = NO;
    _processor->force_silence().store(_silenceCountdownSec > 0.0f);
}

/// Model changes: playback stops and output silence starts over.
/// Call before restarting the Processor, which then stays paused.
- (void)resetToBaseState {
    _isPlaying = NO;
    [self restartOutputSilence];
}

/// What the Reset button does. `then` runs once the model is back.
- (void)resetModelThen:(void (^)(void))then {
    [self restartOutputSilence];
    [self restartProcessorReinitializing:NO completion:then];
}

/// The countdown before output turns on starts over (manual calibration skips it).
- (void)restartOutputSilence {
    if (_processor->manual_delay_mode().load()) {
        [self applyParam:A2aParamForceSilence value:0.0f];
    } else {
        [self startSilenceCountdown];
    }
}

/// Sends `inputLevels`: what the model hears, after input gain. While playing,
/// each frame sends it, measured where the processor assembles the model's
/// input. Stopped, the processor isn't running, so this measures the live
/// input here and applies the gain itself. Loopback adds nothing while
/// stopped (there's no output), so both read the same. Null with an input
/// file while stopped (nothing is playing) or while calibrating (it owns the
/// input).
- (void)updateInputMeter {
    if (_isPlaying) return;
    float left = 0.0f, right = 0.0f;
    BOOL live = _config.input_file_path.empty() && !_calibrationPending && !_calibration.isCalibrating;
    if (!live || ![_audioIO takeInputPeakLeft:&left right:&right]) {
        if (_sendingInputLevels) {
            _sendingInputLevels = NO;
            [self sendStateUpdate:@{@"inputLevels": [NSNull null]}];
        }
        return;
    }
    float gain = std::pow(10.0f, _processor->input_gain_db().load() / 20.0f);
    _sendingInputLevels = YES;
    [self sendStateUpdate:@{@"inputLevels": @{@"peakL": @(std::min(left * gain, 1.0f)),
                                              @"peakR": @(std::min(right * gain, 1.0f))}}];
}

- (void)tick {
    NSTimeInterval now = [NSProcessInfo processInfo].systemUptime;
    double elapsed = _lastTickTime > 0 ? now - _lastTickTime : 0.0;
    _lastTickTime = now;
    [self advanceSilenceCountdown:elapsed];
    [self advanceAutoIncrement:elapsed];
    [self updateInputMeter];
    [self sendSlowState];
}

- (void)sendSlowState {
    NSDictionary* state = [self slowState];
    if ([state isEqualToDictionary:_lastSlowState]) return;
    _lastSlowState = state;
    [self sendStateUpdate:state];
}

- (void)toggleDevDrawer:(id)sender {
    [self sendEvent:@"toggleDevDrawer" value:nil];
}

- (void)uiDidBecomeReady {
    _lastSlowState = nil;
    [self sendStateUpdate:@{@"uiPrefs": [[NSUserDefaults standardUserDefaults] dictionaryForKey:kUiPrefsKey] ?: @{}}];
    [self sendStateUpdate:@{@"paramSpecs": [self paramSpecsState]}];
    [self sendStateUpdate:[_onboarding initialState]];
    [self sendModelList];
    [self sendDevices];
    [self sendPromptPresets];
    if (!_ioOffsetEstimated && ![self isFileInput]) {
        [self sendEvent:@"ioOffsetRecalled" value:@(_processor->io_offset_frames().load())];
    }

    NSArray<NSString*>* local = [_onboarding localModels];
    NSString* savedModel = [[NSUserDefaults standardUserDefaults] stringForKey:kModelNameKey];
    NSString* startModel = _launchModelName
        ?: ((savedModel && [local containsObject:savedModel]) ? savedModel : local.firstObject);
    if (startModel && _config.model_dir.empty() && !_isLoading &&
        ![[NSProcessInfo processInfo].arguments containsObject:@"--skip_model_load"]) {
        [self selectModel:startModel];
    }
}

// ─── Script messages ─────────────────────────────────────────────────────────

- (BOOL)handleScriptMessage:(NSString*)type body:(NSDictionary*)body {
    HelloA2aProcessor* p = _processor;

    if ([type isEqualToString:@"lucky"]) {
        [self rollLucky];
    } else if ([type isEqualToString:@"probe"]) {
        int point=[body[@"point"] intValue];
        if(point>=1 && point<=9) [self chooseVariation:point];
    } else if ([type isEqualToString:@"pinProbe"]) {
        if (!_luckyBusy && !_isLoading) {
            if ([body[@"clear"] boolValue]) _probePin=nil;
            else if ([self presetSaveable]) {
                auto source=p->get_preset_tokens();
                if (warp::validCodes(source))
                    _probePin=@{@"name":_currentPrompt[@"name"] ?: @"A",@"tokens":luckyArray(source)};
            }
            _luckyError=nil;
        }
    } else if ([type isEqualToString:@"undoLucky"]) {
        [self undoLucky:[body[@"all"] boolValue]];
    } else if ([type isEqualToString:@"loop"]) {
        [self handleLoop:body];
    } else if ([type isEqualToString:@"effect"]) {
        [self handleEffect:body];
    } else if ([type isEqualToString:@"warpB"]) {
        [self runOpenPanelForAudio:@"Choose a fixed contrast recording" completion:^(NSURL* url) {
            [self loadWarpAudio:url reference:YES];
        }];
    } else if ([type isEqualToString:@"clearWarpB"]) {
        ++_loadB; _busyB = NO; _warpError = nil;
        [self applyWarpReference:nil];
    } else if ([type isEqualToString:@"param"]) {
        [self applyParam:[body[@"index"] intValue] value:[body[@"value"] floatValue]];
    } else if ([type isEqualToString:@"resetGenerationParams"]) {
        [self resetGenerationParams];
    } else if ([type isEqualToString:@"textPrompt"]) {
        NSString* text = body[@"value"];
        if ([text isKindOfClass:[NSString class]]) {
            [self clearWarpSource];
            p->set_text_prompt(text.UTF8String);
            _currentPrompt = text.length > 0 ? @{@"kind": @"text", @"name": text} : nil;
            [self resetStyleTweaks];
        }
    } else if ([type isEqualToString:@"clearPrompt"]) {
        // An empty text prompt clears text, preset and audio prompts alike.
        [self clearWarpSource];
        p->set_text_prompt("");
        _currentPrompt = nil;
        [self resetStyleTweaks];
    } else if ([type isEqualToString:@"loadAudioPrompt"]) {
        [self runOpenPanelForAudio:@"Select an audio file for the prompt" completion:^(NSURL* url) {
            [self loadWarpAudio:url reference:NO];
        }];
    } else if ([type isEqualToString:@"setRoles"]) {
        NSArray* roles = body[@"roles"];
        if ([roles isKindOfClass:[NSArray class]]) [self applyParam:A2aParamTargetRole value:targetRoleForRoles(roles)];
    } else if ([type isEqualToString:@"toggleRole"]) {
        NSString* role = body[@"role"];
        if ([role isKindOfClass:[NSString class]] && [roleNames() containsObject:role]) {
            NSMutableArray* roles = [rolesForTargetRole(p->target_role().load()) mutableCopy];
            if ([roles containsObject:role]) {
                [roles removeObject:role];
            } else {
                [roles addObject:role];
            }
            [self applyParam:A2aParamTargetRole value:targetRoleForRoles(roles)];
        }
    } else if ([type isEqualToString:@"toggleAutoRole"]) {
        BOOL autoOn = rolesForTargetRole(p->target_role().load()).count == 0;
        NSArray* roles = autoOn ? (_lastRoles ?: roleNames()) : @[];
        [self applyParam:A2aParamTargetRole value:targetRoleForRoles(roles)];
    } else if ([type isEqualToString:@"setMirror"]) {
        NSNumber* value = body[@"value"];
        if ([value isKindOfClass:[NSNumber class]]) [self setMirror:value.floatValue];
    } else if ([type isEqualToString:@"setCoarseStyle"] || [type isEqualToString:@"setFineStyle"]) {
        NSNumber* value = body[@"value"];
        if ([value isKindOfClass:[NSNumber class]]) {
            BOOL coarse = [type isEqualToString:@"setCoarseStyle"];
            [self setStyle:coarse ? A2aParamCoarseStyle : A2aParamFineStyle value:value.floatValue];
        }
    } else if ([type isEqualToString:@"toggleStyleLink"]) {
        [self applyParam:A2aParamStyleLinked value:_styleLinked ? 0.0f : 1.0f];
    } else if ([type isEqualToString:@"selectPreset"]) {
        [self selectPresetWithId:body[@"id"]];
    } else if ([type isEqualToString:@"savePreset"]) {
        NSString* title = body[@"title"];
        if ([title isKindOfClass:[NSString class]]) [self saveUserPresetWithTitle:title];
    } else if ([type isEqualToString:@"renamePreset"]) {
        NSString* title = body[@"title"];
        if ([title isKindOfClass:[NSString class]]) [self renameUserPreset:body[@"id"] title:title];
    } else if ([type isEqualToString:@"deletePreset"]) {
        [self deleteUserPreset:body[@"id"]];
    } else if ([type isEqualToString:@"reorderPresets"]) {
        NSArray* ids = body[@"ids"];
        if ([ids isKindOfClass:[NSArray class]]) [self reorderUserPresets:ids];
    } else if ([type isEqualToString:@"playPreview"]) {
        [self playPreviewWithId:body[@"id"]];
    } else if ([type isEqualToString:@"stopPreview"]) {
        [self stopPreview];
    } else if ([type isEqualToString:@"listLocalModels"]) {
        [self sendModelList];
    } else if ([type isEqualToString:@"selectModel"]) {
        NSString* name = body[@"name"];
        if ([name isKindOfClass:[NSString class]]) [self selectModel:name];
    } else if ([type isEqualToString:@"setSettings"]) {
        [self applySettings:body];
    } else if ([type isEqualToString:@"pickInputFile"]) {
        [self runOpenPanelForAudio:@"Select an audio file to use instead of the microphone" completion:^(NSURL* url) {
            [self changeInputToFile:url.path demo:0 playing:self->_isPlaying];
        }];
    } else if ([type isEqualToString:@"clearInputFile"]) {
        [self useLiveInput];
    } else if ([type isEqualToString:@"startDemo"]) {
        [self startDemo:[body[@"index"] integerValue]];
    } else if ([type isEqualToString:@"togglePlay"]) {
        [self setPlaying:body[@"value"] ? [body[@"value"] boolValue] : !_isPlaying];
    } else if ([type isEqualToString:@"resetModel"]) {
        [self resetModelThen:nil];
    } else if ([type isEqualToString:@"listDevices"]) {
        [self sendDevices];
    } else if ([type isEqualToString:@"setInputDevice"]) {
        [_audioIO setInputDevice:[body[@"id"] unsignedIntValue]];
        [[NSUserDefaults standardUserDefaults] setObject:[_audioIO currentDeviceUID:YES] forKey:kInputDeviceKey];
        // Switch the device before leaving file input: both rebuild audio, and
        // the restart must come last.
        if ([self isFileInput]) {
            [self useLiveInput];
            if (!_ioOffsetEstimated) {
                [self sendEvent:@"ioOffsetRecalled" value:@(_processor->io_offset_frames().load())];
            }
        } else {
            [self loadIoOffsetForDeviceChange];
        }
        [self sendDevices];
    } else if ([type isEqualToString:@"setOutputDevice"]) {
        [self stopPads];
        [_audioIO setOutputDevice:[body[@"id"] unsignedIntValue]];
        [[NSUserDefaults standardUserDefaults] setObject:[_audioIO currentDeviceUID:NO] forKey:kOutputDeviceKey];
        [self routePreviewToCurrentOutputDevice];
        [self loadIoOffsetForDeviceChange];
        [self sendDevices];
    } else if ([type isEqualToString:@"saveAudio"]) {
        [self saveAudio];
    } else if ([type isEqualToString:@"saveTokens"]) {
        [self runSavePanel:@"encoded_tokens.bin" type:[UTType typeWithFilenameExtension:@"bin"] completion:^(NSURL* url) {
            HelloA2aSaveTokens(p, url);
        }];
    } else if ([type isEqualToString:@"startCalibration"]) {
        if (!_config.model_dir.empty() && !_isLoading && !_calibrationPending && !_calibration.isCalibrating) {
            [self stopPads];
            _calibrationPending = YES;
            [self sendStateUpdate:@{@"calibrationResult": [NSNull null], @"calibrationProgress": [NSNull null]}];
            [self resetModelThen:^{
                if (!self->_calibrationPending) return;
                self->_calibrationPending = NO;
                if ([body[@"mode"] isEqualToString:@"manual"]) {
                    if ([self->_calibration startManual]) {
                        [self applyParam:A2aParamForceSilence value:0.0f];
                        [self setPlaying:YES];
                    }
                    [self sendSlowState];
                    return;
                }
                [self->_calibration startWithMode:body[@"mode"] ?: @"sweep"
                                      warmstartMs:body[@"warmstartMs"] ? [body[@"warmstartMs"] intValue] : 1000
                                fullModelPipeline:[body[@"fullModelPipeline"] boolValue]
                                     minSharpness:body[@"minSharpness"] ? [body[@"minSharpness"] floatValue] : 2.0f];
                [self sendSlowState];
            }];
        }
    } else if ([type isEqualToString:@"confirmManualCalibration"]) {
        _calibrationPending = NO;
        [_calibration confirmManual];
        [self setPlaying:NO];
    } else if ([type isEqualToString:@"applyEstimatedOffset"]) {
        [self applyEstimatedOffset];
    } else if ([type isEqualToString:@"cancelCalibration"]) {
        _calibrationPending = NO;
        BOOL wasManual = p->manual_delay_mode().load();
        [_calibration cancel];
        [self setPlaying:wasManual ? NO : _isPlaying];
    } else if ([type isEqualToString:@"setUiPref"]) {
        NSString* key = body[@"key"];
        id value = body[@"value"];
        if (![key isKindOfClass:[NSString class]]) return YES;
        NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
        NSMutableDictionary* prefs = [[defaults dictionaryForKey:kUiPrefsKey] mutableCopy] ?: [NSMutableDictionary dictionary];
        if (!value || value == [NSNull null]) {
            [prefs removeObjectForKey:key];
        } else if ([NSPropertyListSerialization propertyList:value isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
            prefs[key] = value;
        } else {
            return YES;
        }
        [defaults setObject:prefs forKey:kUiPrefsKey];
    } else if ([_onboarding handleMessage:type body:body window:self.view.window]) {
    } else {
        return NO;
    }
    // Report the result now rather than on the next tick, so the UI never
    // has to guess at it.
    [self sendSlowState];
    return YES;
}

- (void)applyParam:(int)index value:(float)value {
    HelloA2aProcessor* p = _processor;
    if (const ParamSpec* spec = specForParam(index)) {
        value = std::clamp(value, (float)spec->min, (float)spec->max);
    }
    if (index==A2aParamStyleVariant || index==A2aParamStyleSubVariant ||
        index==A2aParamStyleSubSubVariant) [self resetLucky];
    switch ((A2aParamIndex)index) {
        case A2aParamLatent: p->warpPatch.latent.store(value); break;
        case A2aParamBite: p->warpPatch.bite.store(value); break;
        case A2aParamAlloy: p->warpPatch.alloy.store(value); break;
        case A2aParamWarpFixed:
            p->warpPatch.fixed.store(value != 0);
            [self updateMirrorGuidance];
            break;
        case A2aParamTemperature:        p->temperature().store(value); break;
        case A2aParamTopK:               p->top_k().store((int)value); break;
        case A2aParamCfgMusicCoCa:       p->cfg_musiccoca().store(value); break;
        case A2aParamCfgAudio:           p->cfg_audio().store(value); break;
        case A2aParamCfgRole:            p->cfg_role().store(value); break;
        case A2aParamIoOffsetFrames:
            if ([self isFileInput]) return;
            p->io_offset_frames().store(value);
            [self saveIoOffset:value];
            break;
        case A2aParamLoopback:           p->loopback().store(value != 0.0f); break;
        case A2aParamLoopbackModelGain:  p->loopback_model_gain().store(value); break;
        case A2aParamInputChannelMode:   p->input_channel_mode().store((int)value); break;
        case A2aParamLoopbackInputGain:  p->loopback_input_gain().store(value); break;
        case A2aParamDadAlpha:           p->dad_alpha().store(value); break;
        case A2aParamTargetRole: {
            p->target_role().store((int)value);
            NSArray<NSString*>* roles = rolesForTargetRole((int)value);
            if (roles.count) _lastRoles = roles;
            break;
        }
        case A2aParamForceSilence:
            _silenceRemaining = -1.0;
            p->force_silence().store(value != 0.0f);
            break;
        case A2aParamStyleVariant:       p->set_style_variant((int)value); break;
        case A2aParamStyleSubVariant:    p->set_style_sub_variant((int)value); break;
        case A2aParamStyleSubSubVariant: p->set_style_sub_sub_variant((int)value); break;
        case A2aParamStyleResolution:    p->set_style_resolution((int)value); break;
        case A2aParamAutoIncrementVariant:
        case A2aParamAutoIncrementSubVariant:
        case A2aParamAutoIncrementSubSubVariant:
            if (value != 0.0f) {
                [_autoIncrementOn addObject:@(index)];
            } else {
                [_autoIncrementOn removeObject:@(index)];
            }
            break;
        case A2aParamAutoIncrementIntervalSec:
            value = std::max(kMinAutoIncrementIntervalSec, value);
            _autoIncrementIntervalSec = value;
            break;
        case A2aParamVolume:
            value = std::clamp(value, 0.0f, 1.0f);
            p->volume().store(value);
            break;
        case A2aParamInputGainDb:        p->input_gain_db().store(value); break;
        case A2aParamOutputGainDb:       p->output_gain_db().store(value); break;
        case A2aParamUseMusicCoCaMapper: p->set_use_musiccoca_mapper(value != 0.0f); break;
        case A2aParamSilenceCountdownSec:
            value = std::max(0.0f, std::round(value));
            _silenceCountdownSec = value;
            if (_silenceRemaining >= 0.0 && !_silenceCountdownStarted) {
                _silenceRemaining = value;
                p->force_silence().store(value > 0.0f);
            }
            break;
        case A2aParamLiveInputStyle:
            value = std::clamp(value, 0.0f, 1.0f);
            p->live_input_style().store(value);
            break;
        case A2aParamCoarseStyle:
            value = std::clamp(value, -1.0f, 1.0f);
            p->coarse_style().store(value);
            break;
        case A2aParamFineStyle:
            value = std::clamp(value, -1.0f, 1.0f);
            p->fine_style().store(value);
            break;
        case A2aParamCoarseFineCutoff:
            value = std::clamp(value, 0.0f, 12.0f);
            p->coarse_fine_cutoff().store(value);
            break;
        case A2aParamMirrorObeysRole:
            p->mirror_obeys_role().store(value != 0.0f);
            break;
        case A2aParamMirrorMode:
            value = value >= 0.5f ? kMirrorModeImproved : kMirrorModeClassic;
            _mirrorMode = (int)value;
            [self updateMirrorGuidance];
            break;
        case A2aParamStyleLinked:
            value = value != 0.0f ? 1.0f : 0.0f;
            _styleLinked = value != 0.0f;
            if (_styleLinked) {
                float mean = 0.5f * ([self coarseStyle] + [self fineStyle]);
                [self setCoarseStyle:mean fineStyle:mean];
            }
            break;
    }

    NSString* key = persistedParamKeys()[@(index)];
    if (key) [MagentaSettings saveParamValue:value forKey:key prefix:self.appKeyPrefix];
}

// ─── Transport & processor lifecycle ─────────────────────────────────────────

/// Prevents macOS App Nap and timer throttling while real-time audio inference
/// is actively playing, without boosting priority above foreground apps or
/// blocking idle system sleep, and releases the assertion when paused/stopped.
- (void)setAppNapDisabled:(BOOL)disabled {
    if (disabled && !_appNapActivity) {
        _appNapActivity = [[NSProcessInfo processInfo]
            beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                              reason:@"Real-time audio inference"];
    } else if (!disabled && _appNapActivity) {
        [[NSProcessInfo processInfo] endActivity:_appNapActivity];
        _appNapActivity = nil;
    }
}

/// Previews and generated playback don't overlap: playing stops a preview.
- (void)setPlaying:(BOOL)playing {
    if (playing) [self stopPreview];
    _isPlaying = playing;
    if (!playing) [self setAppNapDisabled:NO];
    if (_config.model_dir.empty() || _isLoading) return;
    _processor->paused().store(!playing);
    if (playing) {
        [self setAppNapDisabled:YES];
        [_audioIO start];
    } else {
        [self stopPads];
        [_audioIO pause];
    }
}

/// Every input change resets the model and the countdown. `path` nil is live input.
- (void)changeInputToFile:(NSString*)path demo:(NSInteger)demo playing:(BOOL)playing {
    if (playing) [self stopPreview];
    _calibrationPending = NO;
    _demo = demo;
    _config.input_file_path = path ? path.UTF8String : "";
    _isPlaying = playing;
    [self restartOutputSilence];
    [self loadIoOffset];
    [self restartProcessor];
}

/// Loops bundled demo audio as the input and starts playing.
- (void)startDemo:(NSInteger)index {
    NSString* path = [[NSBundle mainBundle] pathForResource:[NSString stringWithFormat:@"demo%ld", (long)index]
                                                     ofType:@"m4a"
                                                inDirectory:@"demo"];
    if (!path) {
        _lastError = [NSString stringWithFormat:@"Demo %ld not found", (long)index];
        return;
    }
    [self changeInputToFile:path demo:index playing:YES];
}

/// Stops playback so a live mic doesn't start sounding mid-play.
- (void)useLiveInput {
    if (![self isFileInput]) return;
    [self changeInputToFile:nil demo:0 playing:NO];
}

- (void)applySettings:(NSDictionary*)body {
    if (body[@"virtualCapacity"]) _config.virtual_capacity = [body[@"virtualCapacity"] intValue];
    if (body[@"loopbackGain"]) _config.loopback_gain = [body[@"loopbackGain"] floatValue];
    if (body[@"loopbackTokens"]) _config.loopback_tokens = [body[@"loopbackTokens"] boolValue];
    [self restartProcessor];
}

- (void)selectModel:(NSString*)name {
    if ([name isEqualToString:_launchModelName]) {
        [self loadModelAtPath:_launch.model_dir name:name];
        return;
    }
    __block std::string modelDir;
    [_onboarding withModelsDirectory:^(NSURL* modelsDir) {
        std::string path = [modelsDir URLByAppendingPathComponent:name].path.UTF8String;
        if (magentart::paths::is_valid_model_dir(path)) modelDir = path;
    }];
    if (modelDir.empty()) {
        [self setError:[NSString stringWithFormat:@"Couldn't load %@: its files are missing or incomplete.", name] kind:@"model"];
        return;
    }
    [[NSUserDefaults standardUserDefaults] setObject:name forKey:kModelNameKey];
    [self loadModelAtPath:modelDir name:name];
}

- (void)loadModelAtPath:(const std::string&)path name:(NSString*)name {
    _calibrationPending = NO;
    _modelName = name;
    _config.model_dir = path;
    applyModelMetadata(path, _config);
    [self applyModelOverrides];
    [self resetToBaseState];
    [self restartProcessor];
}

/// (Re)starts the processor from `_config` and primes it. Model selection and
/// settings changes re-run `init()`; reset only clears the rings and re-primes.
/// Audio pauses for the duration.
- (void)restartProcessor {
    [self restartProcessorReinitializing:YES];
}

- (void)restartProcessorReinitializing:(BOOL)reinitialize {
    [self restartProcessorReinitializing:reinitialize completion:nil];
}

/// `completion` runs once the processor is back and audio has resumed; not
/// if the restart doesn't happen or fails.
- (void)restartProcessorReinitializing:(BOOL)reinitialize completion:(void (^)(void))completion {
    if (_config.model_dir.empty() || _isLoading) return;
    // Nothing to reset into if the last init failed.
    if (!_isInitialized) reinitialize = YES;
    _isLoading = YES;
    _lastError = nil;
    if (reinitialize) {
        [self setError:nil kind:@"model"];
        [self setError:nil kind:@"inputFile"];
    }

    [self setAppNapDisabled:NO];
    [_audioIO pause];
    _processor->stop();
    // Async so it queues behind any frames the old session already dispatched.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self sendEvent:@"timelineReset" value:nil];
    });

    HelloA2aProcessor* p = _processor;
    HelloA2aProcessor::Config config = _config;

    // Everything below can block for seconds: init loads and warms the model,
    // and priming waits on real model steps. The engines are already paused
    // and the inference thread is joined, so nothing else touches the rings
    // until we are done.
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if (reinitialize) {
            // init() replaces the processor's MusicCoCa engine, whose prompt
            // encoder runs on a detached thread that may still be using it
            // (a crash in MLXEngine). Reset skips init() to stay clear of it.
            std::string initError = p->init(config);
            if (!initError.empty()) {
                BOOL fileFailed = p->input_file_failed();
                NSString* detail = [NSString stringWithUTF8String:initError.c_str()];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (fileFailed) {
                        [self setError:@"Couldn't open that audio file." kind:@"inputFile"];
                    } else {
                        [self setError:[NSString stringWithFormat:@"Couldn't load %@: %@", self->_modelName, detail] kind:@"model"];
                    }
                    self->_isInitialized = NO;
                    self->_isLoading = NO;
                    self->_calibrationPending = NO;
                });
                return;
            }
        }

        p->ring_L().reset();
        p->ring_R().reset();
        p->ring_mic_L().reset();
        p->ring_mic_R().reset();
        // The rings restart empty, so the resampler's retained fractional
        // remainder from before the reset would be a discontinuity at the head
        // of the new session.
        [self->_audioIO resetInputConverter];

        // Refill the playout cushion before handing control back. The tuned
        // I/O offset assumes the steady-state invariant
        // mic_backlog + out_queue == virtual_capacity - frame; the ring resets
        // above zero both halves, and the running loop cannot rebuild the
        // cushion on its own (the mic gate paces it at exactly one frame per
        // frame period, the same rate the audio thread drains). Without
        // priming here, a calibration run right after a reset reads a
        // near-empty output queue and lands a too-large offset.
        p->start_and_prime(); // Returns paused.

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_isInitialized = YES;
            self->_isLoading = NO;
            self->_guidanceAvailable = p->has_logit_guidance();
            [self updateMirrorGuidance];
            if (!self->_audioIO.isSetUp) {
                [self restoreAudioDevices];
                NSError* error = nil;
                BOOL audioOK = [self->_audioIO setupWithError:&error];
                [self setError:audioOK ? nil : [self audioDeviceError:error] kind:@"audioDevice"];
                if (!audioOK) {
                    self->_calibrationPending = NO;
                    return;
                }
                [self loadIoOffset];
                [self sendDevices];
            }
            [self setPlaying:self->_isPlaying];
            if (completion) completion();
        });
    });
}

/// Saved devices are only overwritten by an explicit selection, so a device
/// that's missing today (e.g. an unplugged interface) is picked again once it
/// returns. Until then the system default stands in.
- (void)restoreAudioDevices {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    _audioIO.preferredInputUID = [defaults stringForKey:kInputDeviceKey];
    _audioIO.preferredOutputUID = [defaults stringForKey:kOutputDeviceKey];
}

// ─── Models, devices, prompts ────────────────────────────────────────────────

- (void)sendModelList {
    NSMutableArray* names = [[_onboarding localModels] mutableCopy];
    if (_launchModelName && ![names containsObject:_launchModelName]) [names insertObject:_launchModelName atIndex:0];
    [self sendStateUpdate:@{
        @"localModels": names,
        @"modelDescriptions": [_onboarding modelDescriptions],
    }];
}

- (void)sendDevices {
    [self sendStateUpdate:@{
        @"inputDevices": [_audioIO inputDevices],
        @"outputDevices": [_audioIO outputDevices],
    }];
}

- (NSString*)presetsDir {
    return [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"presets"];
}

/// Saved presets live outside the bundle: writing there would break its
/// signature, and rebuilds and updates replace it.
- (NSString*)userPresetsDir {
    NSString* home = [NSString stringWithUTF8String:magentart::paths::get_magenta_home().c_str()];
    return [home stringByAppendingPathComponent:@"warp_presets"];
}

/// `presets.json` in the bundle: a list of groups, each {name, presets}, where
/// each preset is {id, title, tokens}. Groups are shown in file order.
- (NSArray<NSDictionary*>*)factoryPresetGroups {
    if (!_factoryPresetGroups) {
        NSData* data = [NSData dataWithContentsOfFile:[[self presetsDir] stringByAppendingPathComponent:@"presets.json"]];
        NSArray* list = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        _factoryPresetGroups = [list isKindOfClass:[NSArray class]] ? list : @[];
    }
    return _factoryPresetGroups;
}

- (NSDictionary*)factoryPresetWithId:(NSString*)presetId {
    for (NSDictionary* group in [self factoryPresetGroups]) {
        for (NSDictionary* preset in group[@"presets"]) {
            if ([preset[@"id"] isEqual:presetId]) return preset;
        }
    }
    return nil;
}

- (NSString*)dirForPresetId:(NSString*)presetId {
    if (![presetId isKindOfClass:[NSString class]] || presetId.length == 0) return nil;
    if ([self factoryPresetWithId:presetId]) return [self presetsDir];
    // IDs arrive from the UI; keep them from reaching outside the preset folders.
    if ([presetId containsString:@"/"] || [presetId hasPrefix:@"."]) return nil;
    NSString* path = [[self userPresetsDir] stringByAppendingPathComponent:[presetId stringByAppendingPathExtension:@"json"]];
    return [[NSFileManager defaultManager] fileExistsAtPath:path] ? [self userPresetsDir] : nil;
}

/// The preview beside a factory preset: any non-JSON file named after its ID.
/// Saved presets have none.
- (NSString*)previewPathForId:(NSString*)presetId {
    if (![self factoryPresetWithId:presetId]) return nil;
    NSString* dir = [self presetsDir];
    for (NSString* file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil]) {
        if (![file.stringByDeletingPathExtension isEqualToString:presetId]) continue;
        if ([file.pathExtension.lowercaseString isEqualToString:@"json"]) continue;
        return [dir stringByAppendingPathComponent:file];
    }
    return nil;
}

/// Beside the saved presets: their IDs in the user's order. Hidden, so it's
/// never listed as a preset.
- (NSString*)userPresetOrderPath {
    return [[self userPresetsDir] stringByAppendingPathComponent:@".order.json"];
}

/// The saved presets' IDs in display order: those in the order file that still
/// exist, then the rest (e.g. shared presets dropped into the folder) oldest
/// first, where any without `created` count as oldest. Reading never writes the
/// file; every change writes this whole order back.
- (NSArray<NSString*>*)orderedUserPresetIds {
    NSMutableArray<NSString*>* unlisted = [NSMutableArray array];
    NSMutableDictionary<NSString*, NSNumber*>* created = [NSMutableDictionary dictionary];
    NSArray* files = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:[self userPresetsDir] error:nil]
                      sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    for (NSString* file in files) {
        if ([file hasPrefix:@"."] || ![file.pathExtension.lowercaseString isEqualToString:@"json"]) continue;
        NSString* presetId = file.stringByDeletingPathExtension;
        [unlisted addObject:presetId];
        NSNumber* time = [self presetWithId:presetId][@"created"];
        created[presetId] = [time isKindOfClass:[NSNumber class]] ? time : @0;
    }
    NSMutableArray<NSString*>* ordered = [NSMutableArray array];
    NSData* data = [NSData dataWithContentsOfFile:[self userPresetOrderPath]];
    id saved = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if ([saved isKindOfClass:[NSArray class]]) {
        for (id presetId in saved) {
            if (![presetId isKindOfClass:[NSString class]] || ![unlisted containsObject:presetId]) continue;
            [ordered addObject:presetId];
            [unlisted removeObject:presetId];
        }
    }
    [unlisted sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSString* a, NSString* b) {
        return [created[a] compare:created[b]];
    }];
    [ordered addObjectsFromArray:unlisted];
    return ordered;
}

- (void)writeUserPresetOrder {
    NSData* json = [NSJSONSerialization dataWithJSONObject:[self orderedUserPresetIds] options:0 error:nil];
    [json writeToFile:[self userPresetOrderPath] atomically:YES];
}

/// The IDs come from the UI and may be stale: unknown ones are dropped, and
/// any it left out go after the rest in their current order.
- (void)reorderUserPresets:(NSArray*)ids {
    NSArray<NSString*>* current = [self orderedUserPresetIds];
    NSMutableArray<NSString*>* order = [NSMutableArray array];
    for (id presetId in ids) {
        if ([current containsObject:presetId] && ![order containsObject:presetId]) [order addObject:presetId];
    }
    for (NSString* presetId in current) {
        if (![order containsObject:presetId]) [order addObject:presetId];
    }
    NSData* json = [NSJSONSerialization dataWithJSONObject:order options:0 error:nil];
    [json writeToFile:[self userPresetOrderPath] atomically:YES];
    [self sendPromptPresets];
}

/// The factory groups, then the saved presets as a last group with `user` set
/// and no name (the UI labels it), sent even when empty. Each saved preset is
/// a `<id>.json` ({title, tokens, roles, created}).
- (void)sendPromptPresets {
    NSMutableArray* groups = [NSMutableArray array];
    for (NSDictionary* group in [self factoryPresetGroups]) {
        [groups addObject:@{
            @"name": group[@"name"] ?: @"",
            @"user": @NO,
            @"presets": [self presetSummariesForIds:[group[@"presets"] valueForKey:@"id"]],
        }];
    }
    [groups addObject:@{
        @"user": @YES,
        @"presets": [self presetSummariesForIds:[self orderedUserPresetIds]],
    }];
    [self sendStateUpdate:@{@"promptPresets": groups}];
}

/// What the UI lists for each preset; IDs without a readable preset are skipped.
- (NSArray<NSDictionary*>*)presetSummariesForIds:(NSArray<NSString*>*)ids {
    NSMutableArray* presets = [NSMutableArray array];
    for (NSString* presetId in ids) {
        NSDictionary* preset = [self presetWithId:presetId];
        if (!preset) continue;
        [presets addObject:@{
            @"id": presetId,
            @"title": preset[@"title"] ?: presetId,
            @"hasPreview": @([self previewPathForId:presetId] != nil),
            @"roles": presetRoles(preset),
        }];
    }
    return presets;
}

- (NSDictionary*)presetWithId:(NSString*)presetId {
    NSDictionary* preset = [self factoryPresetWithId:presetId];
    if (!preset && [self isUserPresetId:presetId]) {
        NSString* path = [[self userPresetsDir] stringByAppendingPathComponent:[presetId stringByAppendingPathExtension:@"json"]];
        NSData* data = [NSData dataWithContentsOfFile:path];
        preset = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    }
    if (![preset isKindOfClass:[NSDictionary class]] || ![preset[@"tokens"] isKindOfClass:[NSArray class]]) return nil;
    return preset;
}

/// Variants are baked into a preset's tokens, so they start from zero. Roles
/// come from the preset too.
- (void)selectPresetWithId:(NSString*)presetId {
    NSDictionary* preset = [self presetWithId:presetId];
    NSArray* tokens = preset[@"tokens"];
    if (tokens.count == 0) return;
    std::vector<int> styleTokens;
    for (NSNumber* n in tokens) styleTokens.push_back(n.intValue);
    [self clearWarpSource];
    NSDictionary* patch = preset[@"warp"];
    [self applyParam:A2aParamLatent value:0];
    if ([patch isKindOfClass:NSDictionary.class] && [patch[@"version"] intValue] == 1) {
        [self applyWarpReference:patch[@"reference"]];
        NSDictionary* pin=patch[@"probePin"];
        if ([pin isKindOfClass:NSDictionary.class] && [pin[@"name"] isKindOfClass:NSString.class] &&
            !luckyCodes(pin[@"tokens"]).empty()) _probePin=[pin copy];
        [self applyWarpModes:patch[@"modes"]];
        _warpSource = patch[@"source"];
        ++_loadB; _busyB = NO;
        for (NSNumber* key in [self warpKeys]) {
            NSNumber* value = patch[@"params"][key.stringValue];
            if ([value isKindOfClass:NSNumber.class]) [self applyParam:key.intValue value:value.floatValue];
        }
    }
    _processor->set_style_tokens(styleTokens);
    [self resetStyleTweaks];
    NSDictionary* roll=[patch isKindOfClass:NSDictionary.class]?patch[@"lucky"]:nil;
    if([roll isKindOfClass:NSDictionary.class] && [roll[@"name"] isKindOfClass:NSString.class] &&
       luckyCodes(roll[@"root"])==styleTokens && !luckyCodes(roll[@"tokens"]).empty()) {
        _luckyHistory=[NSMutableArray arrayWithObject:roll];
        _luckyRecent=[_luckyHistory mutableCopy];
        [self publishLucky];
    }
    NSArray<NSString*>* roles = presetRoles(preset);
    [self applyParam:A2aParamTargetRole value:targetRoleForRoles(roles)];
    _currentPrompt = @{@"kind": @"preset", @"name": preset[@"title"] ?: presetId, @"id": presetId, @"roles": roles};
}

/// Whether there's a prompt to save: one is set and it's done encoding.
- (BOOL)presetSaveable {
    if (_luckyBusy || _busyA || _busyB || !_currentPrompt || _processor->get_text_encoder_status() == 1) return NO;
    if ([_currentPrompt[@"kind"] isEqual:@"text"] && _processor->get_text_encoder_status()!=2) return NO;
    std::vector<int> current = _processor->get_preset_tokens();
    return std::any_of(current.begin(), current.end(), [](int t) { return t >= 0; });
}

/// Saves the current prompt's preset tokens and loads the new preset, which
/// sounds the same with the variants back at zero.
- (void)saveUserPresetWithTitle:(NSString*)title {
    if (![self presetSaveable]) return;
    std::vector<int> current = _processor->get_preset_tokens();
    if (std::none_of(current.begin(), current.end(), [](int t) { return t >= 0; })) return;
    NSMutableArray* tokens = [NSMutableArray array];
    for (int t : current) [tokens addObject:@(t)];

    NSString* dir = [self userPresetsDir];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString* presetId = [NSUUID UUID].UUIDString.lowercaseString;
    NSData* json = [NSJSONSerialization dataWithJSONObject:@{
        @"title": title,
        @"tokens": tokens,
        @"warp": [self warpSnapshot],
        @"roles": rolesForTargetRole(_processor->target_role().load()),
        @"created": @([NSDate date].timeIntervalSince1970),
    }
                                                   options:0
                                                     error:nil];
    NSString* path = [dir stringByAppendingPathComponent:[presetId stringByAppendingPathExtension:@"json"]];
    if (![json writeToFile:path atomically:YES]) {
        [self reportError:[NSString stringWithFormat:@"Couldn't save the preset to %@", dir] kind:@"preset"];
        return;
    }
    [self writeUserPresetOrder];
    [self sendPromptPresets];
    [self selectPresetWithId:presetId];
    [self sendEvent:@"presetSaved" value:presetId];
}

- (BOOL)isUserPresetId:(NSString*)presetId {
    return [[self dirForPresetId:presetId] isEqualToString:[self userPresetsDir]];
}

- (void)renameUserPreset:(NSString*)presetId title:(NSString*)title {
    if (![self isUserPresetId:presetId]) return;
    NSMutableDictionary* preset = [[self presetWithId:presetId] mutableCopy];
    if (!preset) return;
    preset[@"title"] = title;
    NSData* json = [NSJSONSerialization dataWithJSONObject:preset options:0 error:nil];
    NSString* path = [[self userPresetsDir] stringByAppendingPathComponent:[presetId stringByAppendingPathExtension:@"json"]];
    if (![json writeToFile:path atomically:YES]) return;
    if ([_currentPrompt[@"id"] isEqualToString:presetId]) {
        NSMutableDictionary* prompt = [_currentPrompt mutableCopy];
        prompt[@"name"] = title;
        _currentPrompt = prompt;
    }
    [self writeUserPresetOrder];
    [self sendPromptPresets];
}

/// The sound doesn't change if the deleted preset is playing; its prompt
/// just has no preset behind it anymore, so it can be saved again.
- (void)deleteUserPreset:(NSString*)presetId {
    if (![self isUserPresetId:presetId]) return;
    NSString* path = [[self userPresetsDir] stringByAppendingPathComponent:[presetId stringByAppendingPathExtension:@"json"]];
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    if ([_currentPrompt[@"id"] isEqualToString:presetId]) {
        _currentPrompt = @{@"kind": @"unsaved", @"name": _currentPrompt[@"name"] ?: @""};
    }
    [self writeUserPresetOrder];
    [self sendPromptPresets];
}

/// Pauses playback, as Stop does; it stays paused after the preview.
- (void)playPreviewWithId:(NSString*)presetId {
    [self stopPreview];
    NSString* path = [self previewPathForId:presetId];
    if (!path) return;
    if (_isPlaying) [self setPlaying:NO];
    NSError* error = nil;
    _previewPlayer = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path] error:&error];
    if (!_previewPlayer) {
        NSLog(@"[hello_a2a] Failed to load preview %@: %@", path.lastPathComponent, error.localizedDescription);
        return;
    }
    _previewPlayer.currentDevice = [_audioIO currentDeviceUID:NO];
    if ([_previewPlayer play]) {
        _previewingPresetId = presetId;
    } else {
        NSLog(@"[hello_a2a] Failed to play preview %@ on device %@", path.lastPathComponent, _previewPlayer.currentDevice);
        _previewPlayer = nil;
    }
}

/// `AVAudioPlayer.currentDevice` only takes effect while stopped, so switching
/// devices mid-preview stops, rebinds, and resumes from the same position.
- (void)routePreviewToCurrentOutputDevice {
    if (!_previewPlayer.isPlaying) return;
    NSString* uid = [_audioIO currentDeviceUID:NO];
    if (!uid) {
        [self stopPreview];
        return;
    }
    if ([uid isEqualToString:_previewPlayer.currentDevice]) return;
    NSTimeInterval time = _previewPlayer.currentTime;
    [_previewPlayer stop];
    _previewPlayer.currentDevice = uid;
    _previewPlayer.currentTime = time;
    if (![_previewPlayer play]) [self stopPreview];
}

- (void)stopPreview {
    [_previewPlayer stop];
    _previewPlayer = nil;
    _previewingPresetId = nil;
}

- (NSString*)loopsDir {
    return [[[self effectsPath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"Warp Loops"];
}
- (NSArray*)readLoops {
    NSMutableArray* list=[NSMutableArray array];
    NSString* dir=[self loopsDir];
    for(NSString* key in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
        if (![key hasPrefix:@"Loop "]) continue;
        NSString* folder=[dir stringByAppendingPathComponent:key];
        NSDictionary* meta=[NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:@"Settings.plist"]];
        if ([meta[@"id"] isEqual:key] && meta[@"name"] && meta[@"seconds"] && meta[@"created"])
            [list addObject:[meta dictionaryWithValuesForKeys:@[@"id",@"name",@"seconds",@"created"]]];
    }
    return [list sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"created" ascending:NO]]];
}
- (void)captureLoop:(int)seconds {
    if (_savingLoop) return;
    _loopError=nil;
    auto audio=_processor->capture_loop(std::clamp(seconds,1,16)*48000);
    if(!audio) { _loopError=@"Play some audio first."; return; }
    _savingLoop=YES;
    NSDate* now=NSDate.date;
    NSDateFormatter* fmt=[NSDateFormatter new];fmt.dateFormat=@"yyyy-MM-dd HH.mm.ss.SSS";
    NSString* key=[NSString stringWithFormat:@"Loop %@ %@",[fmt stringFromDate:now],[NSUUID.UUID.UUIDString substringToIndex:5]];
    NSString* root=[self loopsDir];
    NSMutableArray* tokens=[NSMutableArray array];
    for(auto t:_processor->get_preset_tokens()) [tokens addObject:@(t)];
    NSDictionary* info=@{@"id":key,@"created":@(now.timeIntervalSince1970),
        @"name":_currentPrompt[@"name"] ?: @"Live", @"seconds":@(audio->front().size()/48000.),
        @"warp":[self warpSnapshot],@"tokens":tokens,@"model":_modelName ?: @"",
        @"roles":rolesForTargetRole(_processor->target_role().load())};
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSFileManager* fm=NSFileManager.defaultManager;
        NSString* temp=[root stringByAppendingPathComponent:[@"." stringByAppendingString:key]];
        BOOL ok=[fm createDirectoryAtPath:temp withIntermediateDirectories:YES attributes:nil error:nil]
            && [warp::stereo((*audio)[0],(*audio)[1]) writeToFile:[temp stringByAppendingPathComponent:@"Input.wav"] atomically:NO]
            && [warp::stereo((*audio)[2],(*audio)[3]) writeToFile:[temp stringByAppendingPathComponent:@"Output.wav"] atomically:NO]
            && [info writeToFile:[temp stringByAppendingPathComponent:@"Settings.plist"] atomically:NO]
            && [fm moveItemAtPath:temp toPath:[root stringByAppendingPathComponent:key] error:nil];
        if (!ok) [fm removeItemAtPath:temp error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_savingLoop=NO;
            if(ok) {
                NSDictionary* row=[info dictionaryWithValuesForKeys:@[@"id",@"name",@"seconds",@"created"]];
                self->_loops=[@[row] arrayByAddingObjectsFromArray:self->_loops];
            } else self->_loopError=@"Could not save this loop. Check disk space.";
        });
    });
}

- (void)stopPads {
    [_padPlayer stop]; _padPlayer=nil;
}
- (void)handleLoop:(NSDictionary*)msg {
    NSString* action=msg[@"action"];
    if ([action isEqual:@"stop"]) { [self stopPads]; return; }
    if (_calibrationPending || _calibration.isCalibrating) return;
    if ([action isEqual:@"capture"]) { [self captureLoop:[msg[@"seconds"] intValue]]; return; }
    NSString* key=msg[@"id"];
    if(!key || ![[_loops valueForKey:@"id"] containsObject:key])return;
    NSString* dir=[[self loopsDir] stringByAppendingPathComponent:key];
    NSString* path=[dir stringByAppendingPathComponent:[msg[@"input"] boolValue]?@"Input.wav":@"Output.wav"];
    NSURL* url=[NSURL fileURLWithPath:path];
    _loopError=nil;
    if([action isEqual:@"show"]) { [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]]; return; }
    if(![path isEqual:_padPath]) {
        _padData=[NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
        _padPath=_padData?path:nil;
    }
    if (!_padData) { _loopError=@"This recording is missing.";return; }
    if([action isEqual:@"peaks"]) {
        [self sendEvent:@"loopPeaks" value:@{@"id":key,@"input":@([msg[@"input"] boolValue]),@"levels":warp::peaks(_padData)}];
        return;
    }
    int speed=[msg[@"speed"] intValue], pad=[msg[@"pad"] intValue];
    NSData* wav=warp::chop(_padData,pad,[msg[@"reverse"] boolValue],speed<0?24000:speed>0?96000:48000,
                           [msg[@"start"] doubleValue],[msg[@"end"] doubleValue]);
    if([action isEqual:@"saveSlice"]) {
        NSString* file=[NSString stringWithFormat:@"%@ %@ %d · %@.wav",[msg[@"input"] boolValue]?@"Input":@"Output",
                        pad?@"pad":@"take",pad,[NSUUID.UUID.UUIDString substringToIndex:6]];
        url=[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:file]];
        if (![wav writeToURL:url options:NSDataWritingWithoutOverwriting error:nil]) {
            _loopError=@"Could not write the slice.";return;
        }
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
        return;
    }
    if(![action isEqual:@"pad"])return;
    [self stopPads];
    if(wav) _padPlayer=[[AVAudioPlayer alloc] initWithData:wav error:nil];
    _padPlayer.currentDevice=[_audioIO currentDeviceUID:NO];
    _padPlayer.numberOfLoops=[msg[@"repeat"] boolValue]?-1:0;
    _padPlayer.volume=0.75;
    if(![_padPlayer play]) _loopError=@"Could not play this loop on the selected output.";
}

// Effects contain the five Warp controls only. They are local and
// independent of the style/role preset bank and hardware settings.
- (NSString*)effectsPath {
    NSString* home=[NSString stringWithUTF8String:magentart::paths::get_magenta_home().c_str()];
    return [home stringByAppendingPathComponent:@"warp_effects.plist"];
}
- (void)handleEffect:(NSDictionary*)msg {
    NSString* action=msg[@"action"];
    NSString* name=msg[@"name"];
    if (![name isKindOfClass:NSString.class]) return;
    name=[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length || name.length>56) return;
    _effectsError=nil;
    NSMutableArray* list=[_effects mutableCopy];
    NSUInteger index=[list indexOfObjectPassingTest:^BOOL(NSDictionary* item,NSUInteger idx,BOOL* stop){
        return [item[@"name"] caseInsensitiveCompare:name]==NSOrderedSame;
    }];
    NSArray* keys=@[@(A2aParamCoarseStyle),@(A2aParamFineStyle),@(A2aParamLatent),
                    @(A2aParamBite),@(A2aParamAlloy)];
    if ([action isEqual:@"apply"]) {
        if(index==NSNotFound)return;
        NSDictionary* effect=list[index];
        [self applyParam:A2aParamWarpFixed value:1];
        [self applyParam:A2aParamStyleLinked value:0];
        for(NSNumber* k in keys) [self applyParam:k.intValue value:[effect[@"params"][k.stringValue] floatValue]];
        return;
    }
    if ([action isEqual:@"delete"]) {
        if(index==NSNotFound)return;
        [list removeObjectAtIndex:index];
    } else if ([action isEqual:@"save"] || [action isEqual:@"replace"]) {
        if(index!=NSNotFound && ![action isEqual:@"replace"]){_effectsError=@"That name is already saved.";return;}
        NSDictionary* params=[self paramsState];
        NSMutableDictionary* values=[NSMutableDictionary dictionary];
        for(NSNumber* k in keys) values[k.stringValue]=params[k.stringValue];
        NSDictionary* item=@{@"name":name,@"params":values};
        if(index==NSNotFound) [list addObject:item]; else list[index]=item;
    } else return;
    if ([list writeToFile:[self effectsPath] atomically:YES]) _effects=[list copy];
    else _effectsError=@"Could not write the effects bank.";
}

// Save both styles and the musical settings. Transport, device selection,
// monitor gain and latency always belong to the current performance.
- (NSArray<NSNumber*>*)warpKeys {
    return @[@(A2aParamWarpFixed), @(A2aParamMirrorMode), @(A2aParamStyleLinked),
             @(A2aParamTemperature), @(A2aParamTopK), @(A2aParamDadAlpha),
             @(A2aParamCfgMusicCoCa), @(A2aParamCfgAudio), @(A2aParamCfgRole),
             @(A2aParamStyleResolution), @(A2aParamCoarseFineCutoff),
             @(A2aParamLiveInputStyle), @(A2aParamCoarseStyle), @(A2aParamFineStyle),
             @(A2aParamLatent), @(A2aParamBite), @(A2aParamAlloy), @(A2aParamMirrorObeysRole)];
}
- (NSDictionary*)warpSnapshot {
    NSMutableDictionary* params = [NSMutableDictionary dictionary];
    NSDictionary* state = [self paramsState];
    for (NSNumber* k in [self warpKeys]) params[k.stringValue] = state[k.stringValue];
    return @{@"version": @1, @"params": params, @"lucky": _luckyHistory.lastObject ?: @{}, @"modes": _warpModes ?: @[],
             @"source": _warpSource ?: _currentPrompt[@"name"] ?: @"",
             @"reference": _warpReference ?: @{}, @"probePin": _probePin ?: @{}};
}
- (void)applyWarpReference:(NSDictionary*)reference {
    std::vector<int> b;
    if ([reference isKindOfClass:NSDictionary.class] && [reference[@"tokens"] count]==12) {
        for (NSNumber* token in reference[@"tokens"]) {
            if (![token isKindOfClass:NSNumber.class] || token.intValue<0 || token.intValue>=1024) { b.clear(); break; }
            b.push_back(token.intValue);
        }
    }
    _warpReference = b.empty() ? nil : reference;
    _processor->warpPatch.setReference(b);
}
- (void)applyWarpModes:(NSArray*)modes {
    warp::Modes m{};
    if ([modes isKindOfClass:NSArray.class] && modes.count==3) {
        for (int i=0;i<3;i++) m[i] = std::clamp([modes[i] floatValue],0.f,6000.f);
    }
    _warpModes = m[0]>0 ? @[@(m[0]),@(m[1]),@(m[2])] : nil;
    _processor->warpPatch.setModes(m);
}
// A roll changes only the style supplied to the model. The saved source,
// contrast, measured frequencies, role and generation controls stay intact.
- (void)publishLucky {
    NSDictionary* current=_luckyHistory.lastObject;
    _processor->warpPatch.setLucky(luckyCodes(current[@"root"]),luckyCodes(current[@"tokens"]));
}
- (void)resetLucky {
    ++_luckyTicket;
    _luckyBusy=NO;
    _luckyError=nil;
    _luckyRecent=nil;
    if(_luckyHistory.count) {
        _luckyHistory=nil;
        [self publishLucky];
    }
}
- (void)undoLucky:(BOOL)all {
    ++_luckyTicket;
    _luckyBusy=NO;
    _luckyError=nil;
    if(all) [_luckyHistory removeAllObjects];
    else if(_luckyHistory.count) [_luckyHistory removeLastObject];
    [self publishLucky];
}
- (void)rollLucky {
    [self chooseVariation:0];
}

// Zero rolls Lucky. Points 1–9 select deterministic locations relative to A.
// Both share the same undo stack, preset storage and style-token handoff.
- (void)chooseVariation:(int)point {
    if(_isLoading || _luckyBusy || ![self presetSaveable] || !_processor->warpPatch.fixed.load())return;
    auto root=_processor->get_preset_tokens();
    if(!warp::validCodes(root))return;
    int resolution=_processor->get_style_resolution();
    if(resolution<1) { _luckyError=@"Raise style resolution to hear a variation.";return; }
    _luckyError=nil;
    _luckyBusy=YES;
    NSUInteger ticket=++_luckyTicket;
    std::string resources=_config.resources_dir;
    NSArray* groups=[self factoryPresetGroups];
    NSArray* recent=[_luckyRecent copy];
    NSString* dir=[self userPresetsDir];
    uint32_t seed=point ? 0 : arc4random();
    NSDictionary* pin=_probePin;
    auto pinned=luckyCodes(pin[@"tokens"]);
    if (point>=4 && point<=6 && !pinned.empty() &&
        std::equal(root.begin(),root.begin()+std::min(resolution,12),pinned.begin())) {
        _luckyBusy=NO;
        _luckyError=@"A matches the pin. Load a different prompt or clear the pin.";
        return;
    }
    dispatch_async(_warpQueue, ^{
        NSMutableArray* presets=[NSMutableArray array];
        for(NSDictionary* group in groups) [presets addObjectsFromArray:group[@"presets"]];
        // A saved variation must not change the geometry of the next probe.
        NSArray* customFiles=point ? @[] : [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil];
        for(NSString* file in customFiles) {
            if([file hasPrefix:@"."] || ![file.pathExtension isEqual:@"json"])continue;
            NSData* data=[NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:file]];
            id item=data?[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]:nil;
            if([item isKindOfClass:NSDictionary.class]) [presets addObject:item];
        }
        std::vector<warp::Codes> library,previous;
        NSMutableArray* names=[NSMutableArray array];
        for(NSDictionary* preset in presets) {
            auto tokens=luckyCodes(preset[@"tokens"]);
            if(tokens.empty() || ![preset[@"title"] isKindOfClass:NSString.class]) continue;
            library.push_back(std::move(tokens));
            [names addObject:preset[@"title"]];
        }
        for(NSDictionary* roll in recent) previous.push_back(luckyCodes(roll[@"tokens"]));
        NSDictionary* roll=nil;
        try {
            auto* encoder=self->_warpEncoder.get(resources);
            if (encoder && point) {
                int axis=(point-1)/3, step=(point-1)%3+1;
                auto result=warp::probe(*encoder,root,library,pinned,resolution,axis,step);
                if (!result.codes.empty()) {
                    NSString* label=@[@"Outlier",@"Repel",@"Sideways"][axis];
                    NSString* name=[NSString stringWithFormat:@"%@ %@",label,@[@"Nudge",@"Push",@"Far"][step-1]];
                    if (axis==1) name=[name stringByAppendingFormat:@" · %@", result.guide<0 ? pin[@"name"] : names[result.guide]];
                    roll=@{@"name":name,@"root":luckyArray(root),@"tokens":luckyArray(result.codes),
                           @"probe":@(point),@"similarity":@(result.similarity),@"resolution":@(resolution)};
                }
            } else if (encoder) {
                auto result=warp::lucky(*encoder,root,library,previous,resolution,seed);
                if (!result.codes.empty())
                    roll=@{@"name":names[result.index],@"root":luckyArray(root),@"tokens":luckyArray(result.codes)};
            }
        } catch(const std::exception&) {}
        dispatch_async(dispatch_get_main_queue(), ^{
            if(self->_luckyTicket!=ticket)return;
            self->_luckyBusy=NO;
            if(self->_isLoading || !self->_processor->warpPatch.fixed.load() ||
               self->_processor->get_preset_tokens()!=root)return;
            if (point && self->_processor->get_style_resolution()!=resolution) return;
            if(!roll) {
                self->_luckyError=point ? @"No distinct point here. Raise style resolution or try a different path." :
                    @"No close variation at this resolution. Try more style levels.";
                return;
            }
            if ([self->_luckyHistory.lastObject isEqual:roll]) return;
            if(!self->_luckyHistory)self->_luckyHistory=[NSMutableArray array];
            if(!self->_luckyRecent)self->_luckyRecent=[NSMutableArray array];
            [self->_luckyHistory addObject:roll];
            [self->_luckyRecent addObject:roll];
            if(self->_luckyHistory.count>32)[self->_luckyHistory removeObjectAtIndex:0];
            if(self->_luckyRecent.count>3)[self->_luckyRecent removeObjectAtIndex:0];
            [self publishLucky];
        });
    });
}

- (void)clearWarpSource {
    [self resetLucky];
    ++_loadA; _busyA=NO; _warpError=nil; _warpSource=nil;
    [self applyWarpModes:nil];
}
- (void)loadWarpAudio:(NSURL*)url reference:(BOOL)isB {
    NSUInteger ticket = isB ? ++_loadB : ++_loadA;
    if (isB) _busyB=YES; else _busyA=YES;
    _warpError=nil;
    std::string resources=_config.resources_dir;
    dispatch_async(_warpQueue, ^{
        // Own a separate encoder so resets and live playing never wait for the import.
        std::vector<float> samples;
        std::vector<int> tokens;
        bool ok=false;
        warp::Modes modes{};
        try {
            auto* encoder=self->_warpEncoder.get(resources);
            ok=encoder && MagentaReadAudioPromptSamples(url,samples) && warp::encode(*encoder,samples,tokens);
            if (ok && !isB) modes=warp::analyse(samples);
        } catch (const std::exception&) { ok=false; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ticket!=(isB ? self->_loadB : self->_loadA)) return;
            if (isB) self->_busyB=NO; else self->_busyA=NO;
            if (!ok || self->_isLoading) {
                self->_warpError=self->_isLoading ? @"Wait for the model, then load the clip again." : @"Could not encode this clip. Check the first 10 seconds for audio.";
                return;
            }
            NSString* name=url.lastPathComponent;
            if (isB) {
                NSMutableArray* values=[NSMutableArray array];
                for(int t:tokens) [values addObject:@(t)];
                [self applyWarpReference:@{@"name":name,@"tokens":values}];
            } else {
                [self resetLucky];
                self->_warpSource=name;
                [self applyWarpModes:@[@(modes[0]),@(modes[1]),@(modes[2])]];
                self->_processor->set_style_tokens(tokens);
                [self resetStyleTweaks];
                self->_currentPrompt=@{@"kind":@"audio",@"name":name.stringByDeletingPathExtension,@"filename":name};
            }
        });
    });
}

// ─── Panels ──────────────────────────────────────────────────────────────────

- (void)runOpenPanelForAudio:(NSString*)message completion:(void (^)(NSURL* url))completion {
    NSOpenPanel* panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowedContentTypes = @[UTTypeAudio];
    panel.message = message;
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL) completion(panel.URL);
    }];
}

- (void)runSavePanel:(NSString*)filename type:(UTType*)type completion:(void (^)(NSURL* url))completion {
    NSSavePanel* panel = [NSSavePanel savePanel];
    panel.allowedContentTypes = @[type];
    panel.nameFieldStringValue = filename;
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse result) {
        if (result == NSModalResponseOK && panel.URL) completion(panel.URL);
    }];
}

/// Opens where audio was last saved (Music the first time), suggesting the
/// current prompt's name, numbered as Finder numbers copies if it's taken.
- (void)saveAudio {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* lastDir = [[NSUserDefaults standardUserDefaults] stringForKey:kAudioSaveDirKey];
    BOOL isDir = NO;
    NSURL* dir = lastDir && [fm fileExistsAtPath:lastDir isDirectory:&isDir] && isDir
        ? [NSURL fileURLWithPath:lastDir isDirectory:YES]
        : [fm URLsForDirectory:NSMusicDirectory inDomains:NSUserDomainMask].firstObject;

    NSString* base = [self audioSaveBaseName];
    NSString* file = [base stringByAppendingPathExtension:@"wav"];
    for (int n = 2; [fm fileExistsAtPath:[dir.path stringByAppendingPathComponent:file]]; n++) {
        file = [[NSString stringWithFormat:@"%@ %d", base, n] stringByAppendingPathExtension:@"wav"];
    }

    NSSavePanel* panel = [NSSavePanel savePanel];
    panel.allowedContentTypes = @[UTTypeWAV];
    panel.directoryURL = dir;
    panel.nameFieldStringValue = file;
    HelloA2aProcessor* p = _processor;
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK || !panel.URL) return;
        [[NSUserDefaults standardUserDefaults] setObject:panel.URL.URLByDeletingLastPathComponent.path
                                                  forKey:kAudioSaveDirKey];
        HelloA2aSaveAudio(p, panel.URL);
    }];
}

/// The current prompt's name (preset title, text, or audio file name) made
/// safe for a file name and kept short; "T3RM1NAT0R" without a prompt.
- (NSString*)audioSaveBaseName {
    NSString* name = _currentPrompt[@"name"];
    if (![name isKindOfClass:[NSString class]]) name = @"";
    NSCharacterSet* unsafe = [NSCharacterSet characterSetWithCharactersInString:@"/:\n\r\t"];
    name = [[name componentsSeparatedByCharactersInSet:unsafe] componentsJoinedByString:@" "];
    NSMutableCharacterSet* edges = [NSMutableCharacterSet whitespaceCharacterSet];
    [edges addCharactersInString:@"."];
    name = [name stringByTrimmingCharactersInSet:edges];
    if (name.length > 40) {
        NSRange space = [name rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(0, 40)];
        name = [name substringToIndex:space.location != NSNotFound ? space.location : 40];
    }
    return name.length > 0 ? name : @"T3RM1NAT0R";
}

// ─── MIDI ────────────────────────────────────────────────────────────────────

/// Forwards CC and note-on messages from every connected source to the UI,
/// which owns MIDI learn.
- (void)setupMidi {
    __weak HelloA2aController* weakSelf = self;
    OSStatus status = MIDIClientCreateWithBlock(CFSTR("T3RM1NAT0R"), &_midiClient, ^(const MIDINotification* notification) {
        if (notification->messageID == kMIDIMsgSetupChanged) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf connectMidiSources];
            });
        }
    });
    if (status != noErr) {
        NSLog(@"[hello_a2a] Failed to create MIDI client: %d", (int)status);
        return;
    }

    status = MIDIInputPortCreateWithProtocol(_midiClient, CFSTR("T3RM1NAT0R In"), kMIDIProtocol_1_0, &_midiInputPort,
        ^(const MIDIEventList* evtList, void* srcConnRefCon) {
            const MIDIEventPacket* pkt = &evtList->packet[0];
            for (UInt32 i = 0; i < evtList->numPackets; ++i) {
                for (UInt32 w = 0; w < pkt->wordCount; ++w) {
                    uint32_t word = pkt->words[w];
                    if (((word >> 28) & 0xF) != 0x2) continue;  // MIDI 1.0 Channel Voice
                    uint8_t statusNibble = (word >> 16) & 0xF0;
                    uint8_t channel = (word >> 16) & 0x0F;
                    uint8_t data1 = (word >> 8) & 0x7F;
                    uint8_t data2 = word & 0x7F;

                    NSString* type = nil;
                    if (statusNibble == 0xB0) {
                        type = @"cc";
                    } else if (statusNibble == 0x90 && data2 > 0) {
                        type = @"note";
                    }
                    if (!type) continue;
                    NSDictionary* event = @{@"type": type, @"channel": @(channel), @"number": @(data1), @"value": @(data2)};
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [weakSelf sendEvent:@"midiEvent" value:event];
                    });
                }
                pkt = MIDIEventPacketNext(pkt);
            }
        });
    if (status != noErr) {
        NSLog(@"[hello_a2a] Failed to create MIDI input port: %d", (int)status);
        return;
    }
    [self connectMidiSources];
}

/// Listens to every source; re-run when devices come and go.
- (void)connectMidiSources {
    if (!_midiInputPort) return;
    ItemCount sourceCount = MIDIGetNumberOfSources();
    for (ItemCount i = 0; i < sourceCount; ++i) {
        MIDIEndpointRef source = MIDIGetSource(i);
        MIDIPortDisconnectSource(_midiInputPort, source);
        MIDIPortConnectSource(_midiInputPort, source, NULL);
    }
}

@end

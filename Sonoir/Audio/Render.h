#pragma once
#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
typedef struct SMRender SMRender;
typedef struct {
    uint64_t inputTime, outputTime, underruns, overruns, errors, skipped, limited, frames, clamps;
    uint32_t fill;
    float minimumGain;
    uint64_t stressed, signal;
} SMStats;
SMRender *SMCreate(void);
void SMFree(SMRender *);
void SMPrepare(SMRender *, AudioUnit, double);
void SMConfigure(SMRender *, const float *, bool, float);
void SMEnableAnalysis(SMRender *, bool);
bool SMAnalysisEnabled(SMRender *);
int SMRead(SMRender *, float *, float *, int);
SMStats SMInspect(SMRender *);
OSStatus SMInput(void *, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32, AudioBufferList *);
OSStatus SMOutput(void *, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32, UInt32, AudioBufferList *);
static inline AURenderCallbackStruct SMCaptureCallback(SMRender *s) {return (AURenderCallbackStruct){ SMInput,s };}
static inline AURenderCallbackStruct SMPlaybackCallback(SMRender *s) {return (AURenderCallbackStruct){ SMOutput,s };}

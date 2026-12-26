#include "Render.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <mach/mach_time.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2 && ATOMIC_BOOL_LOCK_FREE == 2, "Lock-free CPU required");
enum { CAP=32768, MAX_BLOCK=16384, ANALYSIS=65536, DELAY=1024 };
typedef struct { double b0,b1,b2,a1,a2; } Coeff;
typedef struct { Coeff eq[10]; float volume; } Parameters;
typedef struct { double x,y,xx,yy; } History;
typedef struct { History h[2][10]; Coeff eq[10]; } Bank;
typedef struct {
    float delay[2][DELAY], held[DELAY], value[DELAY], envelope, release;
    uint64_t index[DELAY], head,tail,pos;
    int length;
    double sum;
} Limiter;
struct SMRender {
    AudioUnit input;
    double rate;
    struct { UInt32 count; AudioBuffer buffers[2]; } list;
    float capture[2][MAX_BLOCK], fifo[2][CAP];
    _Atomic uint64_t written, read, inputTime, outputTime, underruns, overruns, errors;
    bool primed;
    // Single producer and single consumer own separate slots. The middle slot
    // is exchanged atomically, with bit 2 indicating a pending update.
    Parameters params[3];
    unsigned writer,reader;
    _Atomic unsigned middle;
    Bank current,next;
    int fade, duration, ramp;
    float volume,target;
    Limiter limiter;
    _Atomic uint64_t skipped,limited,frames,clamps;
    _Atomic uint32_t minimum;
    _Atomic bool active;
    _Atomic uint64_t analysisIn, analysisOut;
    float channels[2][ANALYSIS];
    _Atomic uint64_t stressed, signal;
    double filteredFill,phase;
    unsigned targetFill;
    float previous[2];
};
SMRender *SMCreate(void) { return calloc(1,sizeof(SMRender)); }
void SMFree(SMRender *s) { free(s); }
// Called only after both units stop. Analysis counters stay monotonic.
void SMPrepare(SMRender *s, AudioUnit unit, double rate) {
    s->input=unit; s->rate=rate;
    s->signal=0; s->stressed=0; s->phase=0; s->written=s->read=0; s->primed=false;
    s->inputTime=s->outputTime=mach_absolute_time();
    s->errors=s->overruns=s->underruns=s->limited=s->frames=s->clamps=s->skipped=0;
    s->minimum=1000000;
    s->writer=0; s->reader=1; s->middle=2;
    s->current=(Bank){0}; s->next=(Bank){0};
    for(int b=0;b<10;b++) s->current.eq[b].b0=1;
    s->duration=(int)(rate*.005); s->ramp=s->fade=0; s->volume=s->target=0;
    Limiter *l=&s->limiter;
    memset(l,0,sizeof(*l));
    l->length=fmin(DELAY-1,fmax(2,rate*.002));
    l->sum=l->length; l->envelope=1; l->release=1-exp(-1/(rate*.15));
    for(int i=0;i<DELAY;i++) l->held[i]=1;
    s->list.count=2;
    for(int c=0;c<2;c++) s->list.buffers[c]=(AudioBuffer){1,MAX_BLOCK*4,s->capture[c]};
}
// Control thread only. Same peaking EQ as v12, evaluated in double precision.
void SMConfigure(SMRender *s,const float *g,bool bypass,float volume) {
    const double hz[]={32,64,125,250,500,1000,2000,4000,8000,16000};
    Parameters *p=&s->params[s->writer];
    p->volume=isfinite(volume)?fmaxf(0,fminf(1,volume)):0;
    for(int j=0;j<10;j++){
        double db=g[j];
        if(bypass || !isfinite(db) || fabs(db)<.01 || hz[j]>=s->rate*.5){
            p->eq[j]=(Coeff){1,0,0,0,0}; continue;
        }
        double a=pow(10,fmax(-12,fmin(12,db))/40), w=2*M_PI*hz[j]/s->rate;
        double alpha=sin(w)/2.8, k=1/(1+alpha/a), b=-2*cos(w)*k;
        p->eq[j]=(Coeff){(1+alpha*a)*k,b,(1-alpha*a)*k,b,(1-alpha/a)*k};
    }
    s->writer=atomic_exchange_explicit(&s->middle,s->writer|4,memory_order_acq_rel)&3;
}
static void accept(SMRender *s){
    if(s->fade || !(atomic_load_explicit(&s->middle,memory_order_acquire)&4)) return;
    s->reader=atomic_exchange_explicit(&s->middle,s->reader,memory_order_acq_rel)&3;
    Parameters *p=&s->params[s->reader];
    if(p->volume!=s->target){ s->ramp=s->duration; s->target=p->volume; }
    if(memcmp(p->eq,s->current.eq,sizeof p->eq)){
        s->next=s->current;
        memcpy(s->next.eq,p->eq,sizeof p->eq);
        s->fade=s->duration;
    }
}
static inline double filter(Bank *bank,int c,double x){
    for(int j=0;j<10;j++){
        History *h=&bank->h[c][j];
        Coeff a=bank->eq[j];
        double y=a.b0*x+a.b1*h->x+a.b2*h->xx-a.a1*h->y-a.a2*h->yy;
        *h=(History){x,y,h->x,h->y}; x=y;
    }
    return x;
}
void SMEnableAnalysis(SMRender *s,bool active){s->active=active;}
bool SMAnalysisEnabled(SMRender *s){return s->active;}
int SMRead(SMRender *s,float *dst,float *right,int cap){
    uint64_t r=s->analysisOut, n=s->analysisIn-r;
    if(n>(uint64_t)cap)n=cap;
    if(dst && right)for(int i=0;i<(int)n;i++){
        dst[i]=s->channels[0][(r+i)&(ANALYSIS-1)];
        right[i]=s->channels[1][(r+i)&(ANALYSIS-1)];
    }
    s->analysisOut=r+n;
    return (int)n;
}
static void store(SMRender *s,unsigned n){
    uint64_t w=s->written;
    if(w-s->read+n>CAP){s->overruns++;return;}
    unsigned offset=w&(CAP-1), first=n<CAP-offset?n:CAP-offset;
    for(int c=0;c<2;c++){
        memcpy(s->fifo[c]+offset,s->capture[c],first*4);
        memcpy(s->fifo[c],s->capture[c]+first,(n-first)*4);
    }
    s->written=w+n;
}
OSStatus SMInput(void *ctx, AudioUnitRenderActionFlags *flags,const AudioTimeStamp *time,UInt32 bus,UInt32 n,AudioBufferList *ignored){
    SMRender *s=ctx;
    if(n>MAX_BLOCK){s->errors++;return kAudioUnitErr_TooManyFramesToProcess;}
    for(int c=0;c<2;c++)s->list.buffers[c]=(AudioBuffer){1,n*4,s->capture[c]};
    OSStatus result=AudioUnitRender(s->input,flags,time,1,n,(AudioBufferList *)&s->list);
    if(result!=noErr){s->errors++;return result;}
    s->inputTime=mach_absolute_time();
    store(s,n);
    return noErr;
}
// Stereo-linked sliding minimum, moving average and final sample ceiling from v12.
static inline float limit(Limiter *l,float *a,float *b){
    uint64_t p=l->pos++, mask=DELAY-1;
    float peak=fmaxf(fabsf(*a),fabsf(*b)), needed=peak>.944f?.944f/peak:1;
    while(l->tail>l->head && l->value[(l->tail-1)&mask]>=needed)l->tail--;
    l->value[l->tail&mask]=needed; l->index[l->tail&mask]=p; l->tail++;
    if(p-l->index[l->head&mask]>=(unsigned)l->length)l->head++;
    l->envelope=fminf(l->value[l->head&mask],l->envelope+(1-l->envelope)*l->release);
    l->sum+=(double)l->envelope-l->held[(p-l->length)&mask];
    l->held[p&mask]=l->envelope;
    float gain=fminf(1,l->sum/l->length);
    l->delay[0][p&mask]=*a; l->delay[1][p&mask]=*b;
    *a=l->delay[0][(p-l->length+1)&mask]*gain;
    *b=l->delay[1][(p-l->length+1)&mask]*gain;
    return gain;
}
OSStatus SMOutput(void *ctx,AudioUnitRenderActionFlags *flags,const AudioTimeStamp *time,UInt32 bus,UInt32 n,AudioBufferList *io){
    SMRender *s=ctx;
    if(!io || io->mNumberBuffers!=2 || n>MAX_BLOCK){s->errors++;return kAudio_ParamError;}
    float *out[2];
    for(int c=0;c<2;c++){
        AudioBuffer b=io->mBuffers[c];
        if(!b.mData || b.mDataByteSize<n*4 || b.mNumberChannels!=1){s->errors++;return kAudio_ParamError;}
        out[c]=b.mData;
    }
    s->outputTime=mach_absolute_time();
    uint64_t r=s->read, available=s->written-r;
    if(!n)return noErr;
    if(!s->primed && available>=2*n){
        s->primed=true; s->phase=0;
        s->targetFill=available; s->filteredFill=available;
        for(int c=0;c<2;c++)s->previous[c]=s->fifo[c][r&(CAP-1)];
    }
    unsigned take=s->primed?(available<n?available:n):0;
    if(s->primed && take<n){s->underruns++;s->primed=false;}
    // Only engage the bounded drift servo outside the scheduling deadband.
    // Fractional position carries across callbacks. Interpolate both channels identically.
    double step=1, pos=s->phase;
    if(s->primed){
        s->filteredFill+=(available-s->filteredFill)*fmin(1,n/(2*s->rate));
        double diff=s->filteredFill-s->targetFill;
        double margin=fmax(4,s->targetFill*.15);
        if(fabs(diff)>margin)step+=copysign(fmin(.0005,(fabs(diff)-margin)/s->rate*.15),diff);
    }
    bool interpolate=s->primed && available>=n+3 && (step!=1 || pos!=0);
    if(!interpolate){step=1;pos=0;}
    unsigned consume=interpolate?(unsigned)(pos+n*step):take;
    if(consume+2>available){interpolate=false;consume=take;pos=0;}
    uint64_t m=s->analysisIn;
    bool analyse=s->active;
    if(analyse && m-s->analysisOut+take>ANALYSIS){s->skipped++;analyse=false;}
    accept(s);
    bool signal=false;
    unsigned limited=0,clamps=0,stressed=0;
    float low=1;
    for(unsigned i=0;i<n;i++){
        float v[2]={0,0};
        if(i<take){
            for(int c=0;c<2;c++){
                double at=interpolate?pos+i*step:i;
                unsigned j=(unsigned)at;
                float x=s->fifo[c][(r+j)&(CAP-1)];
                if(interpolate){
                    float t=at-j, a=j?s->fifo[c][(r+j-1)&(CAP-1)]:s->previous[c];
                    float y=s->fifo[c][(r+j+1)&(CAP-1)], z=s->fifo[c][(r+j+2)&(CAP-1)];
                    x+=.5f*t*((y-a)+t*((2*a-5*x+4*y-z)+t*(3*(x-y)+z-a)));
                }
                v[c]=isfinite(x)?x:0;
            }
            signal |= fabsf(v[0])>.0001f || fabsf(v[1])>.0001f;
            if(analyse)for(int c=0;c<2;c++)s->channels[c][(m+i)&(ANALYSIS-1)]=v[c];
        }
        if(s->ramp){s->volume+=(s->target-s->volume)/s->ramp; if(!--s->ramp)s->volume=s->target;}
        for(int c=0;c<2;c++){
            double y=filter(&s->current,c,v[c]);
            if(s->fade)y+=(filter(&s->next,c,v[c])-y)*(1-(s->fade-1)/(double)s->duration);
            v[c]=y*s->volume;
        }
        if(s->fade && !--s->fade)s->current=s->next;
        float g=limit(&s->limiter,v,v+1);
        low=fminf(low,g); limited+=g<.999f; stressed+=g<.89125f;
        clamps+=fabsf(v[0])>.944f || fabsf(v[1])>.944f;
        for(int c=0;c<2;c++)out[c][i]=fmaxf(-.944f,fminf(.944f,v[c]));
    }
    if(consume)for(int c=0;c<2;c++)s->previous[c]=s->fifo[c][(r+consume-1)&(CAP-1)];
    s->phase=interpolate?pos+n*step-consume:0;
    if(signal)s->signal++;
    s->stressed+=stressed;
    s->read=r+consume;
    if(analyse)s->analysisIn=m+take;
    s->limited+=limited; s->frames+=n; s->clamps+=clamps;
    uint32_t scaled=low*1000000;
    if(scaled<s->minimum)s->minimum=scaled;
    return noErr;
}
SMStats SMInspect(SMRender *s){
    uint64_t r=s->read,w=s->written;
    return (SMStats){s->inputTime,s->outputTime,s->underruns,s->overruns,s->errors,s->skipped,
        s->limited,s->frames,s->clamps,(uint32_t)(w-r),s->minimum/1000000.f,s->stressed,s->signal};
}

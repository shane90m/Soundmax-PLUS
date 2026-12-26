// Offline only. No audio device is opened.
#include "../Sonoir/Audio/Render.c"
#include <assert.h>
#include <stdio.h>
#include <pthread.h>
static float left[16384],right[16384],analysisL[65536],analysisR[65536];
static void play(SMRender *s,int n) {
    struct { UInt32 count; AudioBuffer b[2]; } io={2,{{1,n*4,left},{1,n*4,right}}};
    assert(SMOutput(s,NULL,NULL,0,n,(AudioBufferList *)&io)==0);
    for(int i=0;i<n;i++) assert(isfinite(left[i]) && isfinite(right[i]) && fabsf(left[i])<=.944f && fabsf(right[i])<=.944f);
}
static void *update(void *ctx) {
    for(int k=0;k<20000;k++){
        float gains[10]={0};
        gains[k%10]=(k%25)-12;
        SMConfigure(ctx,gains,k%8==0,(k%11)/10.f);
    }
    return NULL;
}
int main(void) {
    SMRender *s=SMCreate(); assert(s);
    SMPrepare(s,NULL,48000);
    store(s,16384);store(s,16384);
    assert(SMInspect(s).fill==CAP);
    store(s,1);assert(SMInspect(s).overruns==1);
    play(s,16384);play(s,16384);assert(!SMInspect(s).fill);
    play(s,512);assert(SMInspect(s).underruns==1);
    const double rates[]={44100,48000,96000,192000,384000};
    for(int j=0;j<5;j++){
        SMPrepare(s,NULL,rates[j]);
        float gains[10]={0}; SMConfigure(s,gains,false,1);
        SMEnableAnalysis(s,true);
        for(int i=0;i<4096;i++){s->capture[0][i]=.5f;s->capture[1][i]=-.25f;}
        store(s,4096);store(s,4096);play(s,4096);
        assert(left[4095]==.5f && right[4095]==-.25f);
        assert(SMRead(s,analysisL,analysisR,65536)==4096 && analysisL[4095]==.5f && analysisR[4095]==-.25f);
        for(int i=0;i<4096;i++)s->capture[0][i]=2;
        for(int k=0;k<22;k++){store(s,4096);play(s,4096);}
        SMStats stats=SMInspect(s);
        assert(stats.skipped>0 && stats.minimumGain<.48 && stats.limited>0 && stats.fill==4096);
        assert(fabsf(left[4095]-.944f)<.00001f && fabsf(right[4095]+.118f)<.00001f);
        SMConfigure(s,gains,false,0);
        store(s,4096);play(s,4096);
        assert(left[4095]==0 && right[4095]==0);
        SMRead(s,NULL,NULL,65536);
    }
    pthread_t t;
    assert(!pthread_create(&t,NULL,update,s));
    for(int i=0;i<3000;i++){store(s,127);play(s,127);}
    pthread_join(t,NULL);
    for(int sign=-1;sign<=1;sign+=2){
        SMPrepare(s,NULL,48000); SMEnableAnalysis(s,false);
        store(s,512);
        for(int i=0;i<13000;i++){
            store(s,256+(i%40==0?sign:0));
            play(s,256);
        }
        SMStats stats=SMInspect(s);
        assert(stats.underruns==0 && stats.overruns==0 && stats.fill>200 && stats.fill<800);
    }
    SMPrepare(s,NULL,48000);SMRead(s,NULL,NULL,65536);SMEnableAnalysis(s,true);
    for(int i=0;i<64;i++){s->capture[0][i]=.25f; s->capture[1][i]=-.25f;}
    store(s,64);store(s,64);play(s,64);
    assert(SMRead(s,analysisL,analysisR,64)==64 && analysisL[0]==.25f && analysisR[0]==-.25f);
    puts("PASS: opposite-phase stereo capture, simulated clock drift in both directions");
    SMFree(s);
    puts("PASS: FIFO full/empty, wrap, drops, stereo, mute, limiter, 5 rates, parameter stress");
    return 0;
}

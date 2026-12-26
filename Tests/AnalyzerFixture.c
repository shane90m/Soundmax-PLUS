#include "../Sonoir/Audio/Render.c"
// Test-only deterministic impulses in opposite channels. No hardware or audio file.
void SMFixture(SMRender *s, int n) {
    uint64_t m=s->analysisIn;
    for(int i=0;i<n;i++){
        float x=i%97==0?.25f:0;
        s->channels[0][(m+i)&(ANALYSIS-1)]=x;
        s->channels[1][(m+i)&(ANALYSIS-1)]=-x;
    }
    s->analysisIn=m+n;
}

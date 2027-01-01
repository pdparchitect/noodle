#include <windows.h>
#include <psapi.h>
#include <vector>
#include <cstdio>
#include <chrono>
using Engine=bool (*)(void*,size_t,const short*,int,int,bool(*)(void*),void(*)(void*,const char*,const char*),void*);
auto load(const char* path){
 FILE *f=nullptr;
 if(fopen_s(&f,path,"rb")) exit(1);
 fseek(f,0,SEEK_END);
 std::vector<char> b(ftell(f)); rewind(f);
 if(fread(b.data(),1,b.size(),f)!=b.size())exit(2);
 fclose(f);return b;
}
int main(int argc,char **argv){
 auto sample=load(argv[1]);
 auto start=std::chrono::steady_clock::now();
 auto model=load(argv[2]);
 auto module=LoadLibraryExA(argv[3],nullptr,LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR|LOAD_LIBRARY_SEARCH_SYSTEM32);
 if(!module)return 4;
 auto supported=(bool (*)())GetProcAddress(module,"NoodleSupportsAVX2");
 if(supported && !supported())return 5;
 auto engine=(Engine)GetProcAddress(module,"NoodleTranscribe");
 if(!engine)return 3;
 auto t=std::chrono::steady_clock::now();
 bool ok=engine(model.data(),model.size(),(short*)sample.data(),sample.size()/2,GetActiveProcessorCount(ALL_PROCESSOR_GROUPS),[](void*){return false;},[](void*,const char* text,const char* lang){printf("%s %s\n",lang,text);},nullptr);
 auto end=std::chrono::steady_clock::now();
 PROCESS_MEMORY_COUNTERS m={};
 GetProcessMemoryInfo(GetCurrentProcess(),&m,sizeof(m));
 printf("%s %.3fs audio %.3fs engine %.3fs including load %.1f MiB peak working set\n",argv[1],sample.size()/32000.,std::chrono::duration<double>(end-t).count(),std::chrono::duration<double>(end-start).count(),m.PeakWorkingSetSize/1048576.);
 return !ok;
}

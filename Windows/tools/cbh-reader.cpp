// GPL-2.0-or-later. Windows port of the supplied cbh-reader.mm.
#include "cbh.h"
#include <fstream>
#include <sstream>
#include <iostream>
#include <iomanip>
#include <string>
#include <map>
#include <vector>
static std::string utf8(const std::string& s) {
 // libcbh text is CP1252 unless already valid UTF-8.
 bool valid=true;for(size_t i=0;i<s.size();){unsigned char c=s[i++];if(c<128)continue;int n=c>=0xC2&&c<=0xDF?1:c>=0xE0&&c<=0xEF?2:c>=0xF0&&c<=0xF4?3:-1;if(n<0||i+n>s.size()){valid=false;break;}for(int j=0;j<n;j++)if(((unsigned char)s[i++]&0xC0)!=0x80)valid=false;}
 if(valid)return s;
 const unsigned cp[]={0x20ac,0x81,0x201a,0x192,0x201e,0x2026,0x2020,0x2021,0x2c6,0x2030,0x160,0x2039,0x152,0x8d,0x17d,0x8f,0x90,0x2018,0x2019,0x201c,0x201d,0x2022,0x2013,0x2014,0x2dc,0x2122,0x161,0x203a,0x153,0x9d,0x17e,0x178};
 std::string out;for(unsigned char c:s){unsigned v=c>=128&&c<160?cp[c-128]:c;if(v<128)out+=char(v);else if(v<2048){out+=char(0xc0|(v>>6));out+=char(0x80|(v&63));}else{out+=char(0xe0|(v>>12));out+=char(0x80|((v>>6)&63));out+=char(0x80|(v&63));}}return out;
}
static std::string quote(const std::string& raw){std::ostringstream o;o<<'"';for(unsigned char c:utf8(raw)){if(c=='"'||c=='\\')o<<'\\'<<char(c);else if(c<32)o<<"\\u"<<std::hex<<std::setw(4)<<std::setfill('0')<<int(c)<<std::dec;else o<<char(c);}o<<'"';return o.str();}
static std::string date(unsigned n,int width){if(!n)return std::string(width,'?');std::ostringstream o;o<<std::setw(width)<<std::setfill('0')<<n;return o.str();}
static std::string name(const std::string& last,const std::string& first){return first.empty()?last:last+", "+first;}
int main(int argc,char** argv){
 if(argc!=3){std::cerr<<"Usage: cbh-reader input.cbh output.json\n";return 1;}
 try{CbhCodec codec;if(codec.open(argv[1])!=OK){std::cerr<<"Cannot open CBH and companion files.\n";return 2;}if(codec.numGames()>5000){std::cerr<<"Import up to 5,000 games.\n";return 3;}std::ostringstream out;out<<"[";
  for(size_t i=0;i<codec.numGames();i++){GameReturnValue game{};if(codec.parseNext(game)!=OK){std::cerr<<"Cannot decode game "<<i+1<<".\n";return 4;}if(i)out<<",";std::map<std::string,std::string> tags;for(auto& t:game.tags)tags[t.tag]=t.value;
   tags["White"]=name(game.whiteName,game.whiteFirstName);tags["Black"]=name(game.blackName,game.blackFirstName);tags["Event"]=game.eventTitle;tags["Site"]=game.eventPlace;
   tags["Date"]=date(game.gameDate.year,4)+"."+date(game.gameDate.month,2)+"."+date(game.gameDate.day,2);
   tags["Round"]=std::to_string(game.round)+(game.subround?"."+std::to_string(game.subround):"");const char* results[]={"*","1-0","0-1","1/2-1/2"};tags["Result"]=results[game.result<4?game.result:0];
   if(game.whiteElo)tags["WhiteElo"]=std::to_string(game.whiteElo);if(game.blackElo)tags["BlackElo"]=std::to_string(game.blackElo);
   out<<"{\"tags\":{";bool first=true;for(auto& [k,v]:tags){if(!first)out<<",";first=false;out<<quote(k)<<":"<<quote(v);}out<<"},\"fen\":"<<quote(game.startFen)<<",\"moves\":[";first=true;
   for(auto& m:game.annotatedMoves){if(m.promote==254)break;if(m.promote==255||m.promote==253)continue;if(m.from>63||m.to>63||m.promote==6){std::cerr<<"Unsupported null or malformed move.\n";return 5;}std::string uci;uci+=char('a'+m.from%8);uci+=char('1'+m.from/8);uci+=char('a'+m.to%8);uci+=char('1'+m.to/8);if(m.promote>=2&&m.promote<=5)uci+="  qrbn"[m.promote];if(!first)out<<",";first=false;out<<quote(uci);}out<<"]}";
  }
  out<<"]";std::ofstream file(argv[2],std::ios::binary);file<<out.str();if(!file){std::cerr<<"Cannot write converted games.\n";return 6;}return 0;
 }catch(const std::exception& e){std::cerr<<"CBH decoding failed: "<<e.what()<<"\n";return 7;}
}


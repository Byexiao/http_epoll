#include "http_util.h"
#include <cstring>
#include <cstddef>

//解析Url(第二个参数就是最后提取的Url)
bool parse_http_url(char* HttpPacket, char* Url, int Urllen) {
    if (HttpPacket == nullptr) return false;
    if (Url == nullptr) return false;

    char* begin_url = strchr(HttpPacket, ' ');
    if (begin_url == nullptr) return false;
    begin_url += 1; // 绕过空格，才是url的起始点

    char* end_url = strchr(begin_url, ' ');
    if (end_url == nullptr) return false;

    if (end_url - begin_url >= Urllen) return false; // 取=，为了给结束符\0留位置(仅限于c风格字符串)

    memset(Url, 0, Urllen);
    memcpy(Url, begin_url, end_url - begin_url);
    return true;
}
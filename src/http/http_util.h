#pragma once

#ifndef HTTP_UTIL_H
#define HTTP_UTIL_H

// 解析HTTP请求报文中的URL
// 参数: HttpPacket - HTTP请求报文缓冲区
//       Url - 用于存储提取出的URL的缓冲区
//       Urllen - Url缓冲区的长度
// 返回: 成功返回true，失败返回false

bool parse_http_url(char* HttpPacket, char* Url, int Urllen);

#endif

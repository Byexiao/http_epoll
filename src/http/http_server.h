#pragma once

#ifndef HTTP_SERVER_H
#define HTTP_SERVER_H

// 处理单个客户端的HTTP请求（接收数据、解析URL、读取文件、发送响应）
// 参数: client_socket - 客户端套接字描述符
// 返回: 无
void handle_client_request(int client_socket);

#endif
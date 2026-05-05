package com.codex.tclusbadbhelper;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.ServerSocket;
import java.net.Socket;

public class BatteryHttpServer {
    public interface StatusProvider {
        BatteryStatus get();
    }

    private final int port;
    private final StatusProvider provider;
    private volatile boolean running;
    private Thread thread;
    private ServerSocket serverSocket;

    public BatteryHttpServer(int port, StatusProvider provider) {
        this.port = port;
        this.provider = provider;
    }

    public synchronized void start() {
        if (running) {
            return;
        }
        running = true;
        thread = new Thread(new Runnable() {
            @Override
            public void run() {
                loop();
            }
        }, "battery-http-server");
        thread.start();
    }

    public synchronized void stop() {
        running = false;
        if (serverSocket != null) {
            try {
                serverSocket.close();
            } catch (IOException ignored) {
                // 关闭服务时忽略 socket close 竞态。
            }
        }
    }

    private void loop() {
        try {
            serverSocket = new ServerSocket(port);
            while (running) {
                Socket socket = serverSocket.accept();
                handle(socket);
            }
        } catch (IOException ignored) {
            // stop() 会主动关闭 serverSocket，属于正常路径。
        }
    }

    private void handle(Socket socket) {
        try {
            BufferedReader reader = new BufferedReader(new InputStreamReader(socket.getInputStream()));
            String firstLine = reader.readLine();
            String line;
            while ((line = reader.readLine()) != null) {
                if ("".equals(line)) {
                    break;
                }
            }
            BatteryStatus status = provider.get();
            String body;
            String contentType;
            if (firstLine != null && firstLine.startsWith("GET /battery")) {
                body = status.toJson();
                contentType = "application/json";
            } else {
                body = status.summary() + "\nGET /battery 可返回 JSON\n";
                contentType = "text/plain; charset=utf-8";
            }
            byte[] bytes = body.getBytes("UTF-8");
            OutputStream out = socket.getOutputStream();
            out.write(("HTTP/1.1 200 OK\r\n"
                    + "Content-Type: " + contentType + "\r\n"
                    + "Cache-Control: no-store\r\n"
                    + "Content-Length: " + bytes.length + "\r\n"
                    + "Connection: close\r\n\r\n").getBytes("UTF-8"));
            out.write(bytes);
            out.flush();
        } catch (IOException ignored) {
            // 单次请求失败不影响后台服务。
        } finally {
            try {
                socket.close();
            } catch (IOException ignored) {
                // 忽略。
            }
        }
    }
}

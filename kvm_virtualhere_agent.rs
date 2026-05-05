use std::env;
use std::fs;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const DEFAULT_PORT: u16 = 8767;

#[derive(Clone, Debug)]
struct Config {
    host: String,
    port: u16,
    vh_client: String,
    device_address: String,
    device_keyword: String,
    dry_run: bool,
}

#[derive(Debug)]
struct HttpRequest {
    method: String,
    path: String,
    body: String,
}

fn main() {
    let config = match parse_args() {
        Ok(config) => config,
        Err(message) => {
            eprintln!("{}", message);
            eprintln!("{}", usage());
            std::process::exit(2);
        }
    };

    let bind_addr = format!("{}:{}", config.host, config.port);
    let listener = match TcpListener::bind(&bind_addr) {
        Ok(listener) => listener,
        Err(error) => {
            eprintln!("bind {} failed: {}", bind_addr, error);
            std::process::exit(1);
        }
    };

    println!(
        "Listening on http://{}; vh_client={}; device_address={}",
        bind_addr,
        config.vh_client,
        if config.device_address.is_empty() {
            "(auto)"
        } else {
            config.device_address.as_str()
        }
    );

    let shared = Arc::new(config);
    for stream in listener.incoming() {
        match stream {
            Ok(stream) => {
                let config = Arc::clone(&shared);
                thread::spawn(move || handle_stream(stream, config));
            }
            Err(error) => eprintln!("accept failed: {}", error),
        }
    }
}

fn parse_args() -> Result<Config, String> {
    let mut config = Config {
        host: "0.0.0.0".to_string(),
        port: env::var("KVM_AGENT_PORT")
            .ok()
            .and_then(|value| value.parse::<u16>().ok())
            .unwrap_or(DEFAULT_PORT),
        vh_client: env::var("VH_CLIENT").unwrap_or_else(|_| default_virtualhere_client()),
        device_address: env::var("VH_DEVICE_ADDRESS").unwrap_or_default(),
        device_keyword: env::var("VH_DEVICE_KEYWORD").unwrap_or_else(|_| "Logitech".to_string()),
        dry_run: env::var("KVM_AGENT_DRY_RUN").map(|value| value == "1").unwrap_or(false),
    };

    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--help" | "-h" => {
                println!("{}", usage());
                std::process::exit(0);
            }
            "--host" => config.host = next_arg(&mut args, "--host")?,
            "--port" => {
                let value = next_arg(&mut args, "--port")?;
                config.port = value
                    .parse::<u16>()
                    .map_err(|_| format!("invalid --port: {}", value))?;
            }
            "--vh-client" => config.vh_client = next_arg(&mut args, "--vh-client")?,
            "--device-address" => config.device_address = next_arg(&mut args, "--device-address")?,
            "--device-keyword" => config.device_keyword = next_arg(&mut args, "--device-keyword")?,
            "--dry-run" => config.dry_run = true,
            other => return Err(format!("unknown argument: {}", other)),
        }
    }

    Ok(config)
}

fn next_arg(args: &mut impl Iterator<Item = String>, name: &str) -> Result<String, String> {
    args.next().ok_or_else(|| format!("missing value for {}", name))
}

fn usage() -> &'static str {
    "Usage: kvm_virtualhere_agent [--host 0.0.0.0] [--port 8767] [--vh-client PATH] [--device-address ADDR] [--device-keyword Logitech] [--dry-run]"
}

fn handle_stream(mut stream: TcpStream, config: Arc<Config>) {
    let request = match read_request(&mut stream) {
        Ok(request) => request,
        Err(error) => {
            let _ = write_json(&mut stream, 400, &json_obj(&[("ok", "false"), ("message", &json_string(&error))]));
            return;
        }
    };

    let response = route_request(&request, &config);
    let _ = write_json(&mut stream, response.0, &response.1);
}

fn read_request(stream: &mut TcpStream) -> Result<HttpRequest, String> {
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .map_err(|error| error.to_string())?;

    let mut data = Vec::new();
    let mut buffer = [0_u8; 4096];
    let mut header_end = None;
    let mut content_length = 0_usize;

    loop {
        let n = stream.read(&mut buffer).map_err(|error| error.to_string())?;
        if n == 0 {
            break;
        }
        data.extend_from_slice(&buffer[..n]);
        if header_end.is_none() {
            header_end = find_header_end(&data);
            if let Some(end) = header_end {
                let headers = String::from_utf8_lossy(&data[..end]).to_string();
                content_length = parse_content_length(&headers);
            }
        }
        if let Some(end) = header_end {
            if data.len() >= end + 4 + content_length {
                break;
            }
        }
        if data.len() > 1024 * 1024 {
            return Err("request too large".to_string());
        }
    }

    let end = header_end.ok_or_else(|| "invalid HTTP request".to_string())?;
    let head = String::from_utf8_lossy(&data[..end]).to_string();
    let body_start = end + 4;
    let body_end = std::cmp::min(data.len(), body_start + content_length);
    let body = String::from_utf8_lossy(&data[body_start..body_end]).to_string();

    let mut lines = head.lines();
    let first = lines.next().ok_or_else(|| "missing request line".to_string())?;
    let mut first_parts = first.split_whitespace();
    let method = first_parts.next().unwrap_or("").to_string();
    let path = first_parts.next().unwrap_or("").to_string();
    if method.is_empty() || path.is_empty() {
        return Err("invalid request line".to_string());
    }

    Ok(HttpRequest {
        method,
        path,
        body,
    })
}

fn find_header_end(data: &[u8]) -> Option<usize> {
    data.windows(4).position(|window| window == b"\r\n\r\n")
}

fn parse_content_length(headers: &str) -> usize {
    for line in headers.lines() {
        if let Some((name, value)) = line.split_once(':') {
            if name.trim().eq_ignore_ascii_case("content-length") {
                return value.trim().parse::<usize>().unwrap_or(0);
            }
        }
    }
    0
}

fn route_request(request: &HttpRequest, config: &Config) -> (u16, String) {
    let path = request.path.split('?').next().unwrap_or(&request.path);
    if request.method == "GET" && (path == "/" || path == "/status") {
        return (200, status_json(config));
    }

    if request.method != "POST" {
        return (
            405,
            json_obj(&[("ok", "false"), ("message", "\"method not allowed\"")]),
        );
    }

    match path {
        "/status" => (200, status_json(config)),
        "/list" => {
            let result = run_vh(config, "LIST");
            let code = if result.0 == 0 { 200 } else { 500 };
            (
                code,
                json_obj(&[
                    ("ok", bool_json(result.0 == 0)),
                    ("code", &result.0.to_string()),
                    ("output", &json_string(&result.1)),
                ]),
            )
        }
        "/use" => use_device(config, &extract_device_address(&request.body)),
        "/release" => release_device(config, &extract_device_address(&request.body)),
        _ => (
            404,
            json_obj(&[("ok", "false"), ("message", "\"not found\"")]),
        ),
    }
}

fn status_json(config: &Config) -> String {
    json_obj(&[
        ("ok", "true"),
        ("service", "\"kvm_virtualhere_agent_rs\""),
        ("client", &json_string(&config.vh_client)),
        ("deviceAddress", &json_string(&config.device_address)),
        ("deviceKeyword", &json_string(&config.device_keyword)),
        ("dryRun", bool_json(config.dry_run)),
        ("time", &unix_time().to_string()),
    ])
}

fn use_device(config: &Config, requested: &str) -> (u16, String) {
    match resolve_device_address(config, requested) {
        Ok((address, source)) => {
            let command = format!("USE,{}", address);
            let result = run_vh(config, &command);
            let code = if result.0 == 0 { 200 } else { 500 };
            (
                code,
                json_obj(&[
                    ("ok", bool_json(result.0 == 0)),
                    ("action", "\"use\""),
                    ("address", &json_string(&address)),
                    ("source", &json_string(&source)),
                    ("code", &result.0.to_string()),
                    ("output", &json_string(&result.1)),
                ]),
            )
        }
        Err(message) => (
            500,
            json_obj(&[("ok", "false"), ("message", &json_string(&message))]),
        ),
    }
}

fn release_device(config: &Config, requested: &str) -> (u16, String) {
    let resolved = resolve_device_address(config, requested);
    if let Ok((address, source)) = &resolved {
        let command = format!("STOP USING,{}", address);
        let result = run_vh(config, &command);
        if result.0 == 0 {
            return (
                200,
                json_obj(&[
                    ("ok", "true"),
                    ("action", "\"release\""),
                    ("address", &json_string(address)),
                    ("source", &json_string(source)),
                    ("code", "0"),
                    ("output", &json_string(&result.1)),
                ]),
            );
        }
    }

    let result = run_vh(config, "STOP USING ALL LOCAL");
    let code = if result.0 == 0 { 200 } else { 500 };
    (
        code,
        json_obj(&[
            ("ok", bool_json(result.0 == 0)),
            ("action", "\"release_all_local\""),
            ("address", &json_string(resolved.as_ref().map(|value| value.0.as_str()).unwrap_or(""))),
            ("source", &json_string(resolved.as_ref().map(|value| value.1.as_str()).unwrap_or("fallback"))),
            ("code", &result.0.to_string()),
            ("output", &json_string(&result.1)),
        ]),
    )
}

fn resolve_device_address(config: &Config, requested: &str) -> Result<(String, String), String> {
    if !requested.is_empty() {
        return Ok((requested.to_string(), "request".to_string()));
    }
    if !config.device_address.is_empty() {
        return Ok((config.device_address.clone(), "config".to_string()));
    }

    let result = run_vh(config, "LIST");
    if result.0 != 0 {
        return Err(result.1);
    }

    let keyword = config.device_keyword.to_lowercase();
    for line in result.1.lines() {
        if !line.to_lowercase().contains(&keyword) {
            continue;
        }
        if let Some(address) = extract_virtualhere_address(line) {
            return Ok((address, format!("auto:{}", line.trim())));
        }
    }

    Err(format!(
        "device keyword not found: {}; LIST={}",
        config.device_keyword,
        compact(&result.1, 500)
    ))
}

fn run_vh(config: &Config, command: &str) -> (i32, String) {
    if config.dry_run {
        return (
            0,
            format!("DRY_RUN {} -t {}", config.vh_client, command),
        );
    }

    match Command::new(&config.vh_client).arg("-t").arg(command).output() {
        Ok(output) => {
            let mut text = String::new();
            text.push_str(&String::from_utf8_lossy(&output.stdout));
            text.push_str(&String::from_utf8_lossy(&output.stderr));
            (
                output.status.code().unwrap_or(1),
                text.trim().to_string(),
            )
        }
        Err(error) => (127, format!("failed to execute {}: {}", config.vh_client, error)),
    }
}

fn extract_virtualhere_address(line: &str) -> Option<String> {
    for token in line.split_whitespace() {
        let cleaned = token.trim_matches(|ch: char| {
            ch == ',' || ch == ';' || ch == '(' || ch == ')' || ch == '[' || ch == ']'
        });
        if looks_like_virtualhere_address(cleaned) {
            return Some(cleaned.to_string());
        }
    }
    None
}

fn looks_like_virtualhere_address(value: &str) -> bool {
    let Some(dot_index) = value.rfind('.') else {
        return false;
    };
    if dot_index == 0 || dot_index + 1 >= value.len() {
        return false;
    }
    value[dot_index + 1..].chars().all(|ch| ch.is_ascii_digit())
        && value[..dot_index]
            .chars()
            .all(|ch| ch.is_ascii_alphanumeric() || ch == '_' || ch == '-' || ch == '.' || ch == ':' )
}

fn extract_device_address(body: &str) -> String {
    let key = "\"deviceAddress\"";
    let Some(key_pos) = body.find(key) else {
        return String::new();
    };
    let after_key = &body[key_pos + key.len()..];
    let Some(colon_pos) = after_key.find(':') else {
        return String::new();
    };
    let after_colon = after_key[colon_pos + 1..].trim_start();
    if !after_colon.starts_with('"') {
        return String::new();
    }

    let mut escaped = false;
    let mut value = String::new();
    for ch in after_colon[1..].chars() {
        if escaped {
            value.push(match ch {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                '"' => '"',
                '\\' => '\\',
                other => other,
            });
            escaped = false;
        } else if ch == '\\' {
            escaped = true;
        } else if ch == '"' {
            break;
        } else {
            value.push(ch);
        }
    }
    value.trim().to_string()
}

fn write_json(stream: &mut TcpStream, code: u16, body: &str) -> std::io::Result<()> {
    let reason = match code {
        200 => "OK",
        400 => "Bad Request",
        404 => "Not Found",
        405 => "Method Not Allowed",
        500 => "Internal Server Error",
        _ => "OK",
    };
    let bytes = body.as_bytes();
    write!(
        stream,
        "HTTP/1.1 {} {}\r\nContent-Type: application/json; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        code,
        reason,
        bytes.len()
    )?;
    stream.write_all(bytes)?;
    stream.flush()
}

fn json_obj(fields: &[(&str, &str)]) -> String {
    let mut result = String::from("{\n");
    for (index, (name, value)) in fields.iter().enumerate() {
        if index > 0 {
            result.push_str(",\n");
        }
        result.push_str("  ");
        result.push_str(&json_string(name));
        result.push_str(": ");
        result.push_str(value);
    }
    result.push_str("\n}");
    result
}

fn json_string(value: &str) -> String {
    let mut result = String::from("\"");
    for ch in value.chars() {
        match ch {
            '"' => result.push_str("\\\""),
            '\\' => result.push_str("\\\\"),
            '\n' => result.push_str("\\n"),
            '\r' => result.push_str("\\r"),
            '\t' => result.push_str("\\t"),
            ch if ch.is_control() => result.push(' '),
            ch => result.push(ch),
        }
    }
    result.push('"');
    result
}

fn bool_json(value: bool) -> &'static str {
    if value {
        "true"
    } else {
        "false"
    }
}

fn unix_time() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_else(|_| Duration::from_secs(0))
        .as_secs()
}

fn compact(value: &str, limit: usize) -> String {
    let compacted = value
        .lines()
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    if compacted.len() > limit {
        compacted[..limit].to_string()
    } else {
        compacted
    }
}

fn default_virtualhere_client() -> String {
    let mut candidates = Vec::new();
    match env::consts::OS {
        "macos" => {
            candidates.push("/Applications/VirtualHere/VirtualHere.app/Contents/MacOS/VirtualHere".to_string());
            candidates.push("/opt/homebrew/bin/vhuit64".to_string());
            candidates.push("/usr/local/bin/vhuit64".to_string());
            candidates.push("/opt/homebrew/bin/vhclientx86_64".to_string());
            candidates.push("/usr/local/bin/vhclientx86_64".to_string());
        }
        "windows" => {
            candidates.push(r"C:\Program Files\VirtualHere\vhui64.exe".to_string());
            candidates.push(r"C:\Program Files (x86)\VirtualHere\vhui64.exe".to_string());
            candidates.push(r"C:\Program Files\VirtualHere USB Client\vhui64.exe".to_string());
        }
        _ => {
            candidates.push("/usr/sbin/vhclientx86_64".to_string());
            candidates.push("/usr/local/bin/vhclientx86_64".to_string());
            candidates.push("/usr/bin/vhclientx86_64".to_string());
            candidates.push("/usr/local/bin/vhuit64".to_string());
        }
    }

    for name in ["vhui64.exe", "vhui32.exe", "vhclientx86_64", "vhuit64", "VirtualHere"] {
        if let Some(path) = which(name) {
            candidates.insert(0, path);
        }
    }

    for candidate in &candidates {
        if Path::new(candidate).exists() {
            return candidate.clone();
        }
    }
    candidates
        .first()
        .cloned()
        .unwrap_or_else(|| "vhui64.exe".to_string())
}

fn which(name: &str) -> Option<String> {
    let path_var = env::var_os("PATH")?;
    let path_exts = if env::consts::OS == "windows" {
        env::var("PATHEXT")
            .unwrap_or_else(|_| ".EXE;.BAT;.CMD".to_string())
            .split(';')
            .map(|value| value.to_string())
            .collect::<Vec<_>>()
    } else {
        vec!["".to_string()]
    };

    for dir in env::split_paths(&path_var) {
        for ext in &path_exts {
            let mut candidate = PathBuf::from(&dir);
            candidate.push(format!("{}{}", name, ext));
            if is_executable_candidate(&candidate) {
                return Some(candidate.to_string_lossy().into_owned());
            }
        }
    }
    None
}

fn is_executable_candidate(path: &Path) -> bool {
    if !path.exists() || !path.is_file() {
        return false;
    }
    if env::consts::OS == "windows" {
        return true;
    }
    fs::metadata(path)
        .map(|metadata| {
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                metadata.permissions().mode() & 0o111 != 0
            }
            #[cfg(not(unix))]
            {
                let _ = metadata;
                true
            }
        })
        .unwrap_or(false)
}

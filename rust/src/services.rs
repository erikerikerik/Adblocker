use crate::engine::Engine;
use hickory_proto::op::{Message, MessageType, OpCode, ResponseCode};
use serde_json::{json, Value};
use std::{
    fs,
    io::{self, Read},
    net::UdpSocket,
    path::Path,
    sync::{mpsc, Arc, Mutex},
    thread,
    time::{Duration, Instant},
};
use tiny_http::{Method, Response, Server};
pub type State = Arc<Mutex<Engine>>;
pub fn secret(root: &Path) -> io::Result<String> {
    use std::os::unix::fs::PermissionsExt;
    fs::create_dir_all(root)?;
    fs::set_permissions(root, fs::Permissions::from_mode(0o700))?;
    let file = root.join("pairing");
    if file.exists() {
        let s = fs::read_to_string(&file)?;
        if s.len() == 64 {
            return Ok(s);
        }
    }
    let mut buf = [0u8; 32];
    fs::File::open("/dev/urandom")?.read_exact(&mut buf)?;
    let token: String = buf.iter().map(|b| format!("{b:02x}")).collect();
    fs::write(file, &token)?;
    Ok(token)
}
pub fn bridge(state: State, key: String) -> Result<(), String> {
    let server = Server::http("127.0.0.1:38471").map_err(|e| e.to_string())?;
    thread::spawn(move || {
        for mut req in server.incoming_requests() {
            if req.method() != &Method::Post
                || req.url() != "/sync"
                || !req
                    .headers()
                    .iter()
                    .any(|h| h.field.equiv("X-StreamGuard") && h.value.as_str() == key)
            {
                let _ = req.respond(Response::empty(403));
                continue;
            }
            let Ok(body) = serde_json::from_reader::<_, Value>(req.as_reader().take(65536)) else {
                let _ = req.respond(Response::empty(400));
                continue;
            };
            let client = body["client"].as_str().unwrap_or("");
            if !matches!(client, "Brave" | "Firefox") {
                let _ = req.respond(Response::empty(400));
                continue;
            }
            let mut e = state.lock().unwrap();
            let rev = body["revision"].as_str().unwrap_or("");
            e.clients.insert(
                client.into(),
                (Instant::now(), rev.into(), body["paused"] == true),
            );
            let modern = body["timers"] == true;
            let revision = if modern {
                e.policy.revision.clone()
            } else {
                format!("legacy-{}", e.policy.revision)
            };
            let current = rev == revision;
            if current {
                for event in body["events"].as_array().into_iter().flatten().take(100) {
                    let Some(host) = event["host"].as_str() else {
                        continue;
                    };
                    if host.len() > 253 {
                        continue;
                    }
                    let Some(id) = event["id"].as_u64() else {
                        continue;
                    };
                    let Some(rule) = e.policy.compiled.get((id as usize).wrapping_sub(1)) else {
                        continue;
                    };
                    let blocked = rule["action"]["type"] == "block";
                    e.record(
                        client,
                        host,
                        if blocked {
                            "Block match"
                        } else {
                            "Allow match"
                        },
                    );
                }
            }
            let mut result = json!({"revision":revision,"paused":e.policy.paused});
            if !current {
                let len = if modern {
                    e.policy.compiled.len()
                } else {
                    e.policy.permanent
                };
                result["rules"] = Value::Array(e.policy.compiled[..len].to_vec());
                if modern {
                    result["expires"] = json!(e.policy.expires);
                }
            }
            drop(e);
            let _ = req.respond(Response::from_data(serde_json::to_vec(&result).unwrap()));
        }
    });
    Ok(())
}
pub fn start_dns(state: State) -> io::Result<mpsc::Sender<()>> {
    let sock = UdpSocket::bind("127.0.0.1:15353")?;
    sock.set_read_timeout(Some(Duration::from_millis(250)))?;
    let (tx, rx) = mpsc::channel();
    thread::spawn(move || {
        let mut buf = [0; 4096];
        while matches!(rx.try_recv(), Err(mpsc::TryRecvError::Empty)) {
            let Ok((len, peer)) = sock.recv_from(&mut buf) else {
                continue;
            };
            if let Some(reply) = answer(&buf[..len], &state) {
                let _ = sock.send_to(&reply, peer);
            }
        }
    });
    Ok(tx)
}
fn answer(packet: &[u8], state: &State) -> Option<Vec<u8>> {
    let q = Message::from_vec(packet).ok()?;
    if q.message_type() != MessageType::Query
        || q.op_code() != OpCode::Query
        || q.queries().len() != 1
    {
        return None;
    }
    let host = q
        .query()?
        .name()
        .to_ascii()
        .trim_end_matches('.')
        .to_ascii_lowercase();
    let e = state.lock().unwrap();
    let block = !e.policy.paused && e.policy.blocked(&host);
    let upstream = e.policy.upstream;
    drop(e);
    let mut reply = Message::new();
    reply
        .set_id(q.id())
        .set_message_type(MessageType::Response)
        .set_recursion_desired(q.recursion_desired())
        .set_recursion_available(true)
        .add_query(q.query()?.clone());
    let mut result = "Blocked";
    if block {
        reply.set_response_code(ResponseCode::NXDomain);
    } else if let Ok(data) = forward(packet, &q, upstream) {
        state.lock().unwrap().record("DNS", &host, "Forwarded");
        return Some(data);
    } else {
        reply.set_response_code(ResponseCode::ServFail);
        result = "Error";
    }
    state.lock().unwrap().record("DNS", &host, result);
    reply.to_vec().ok()
}
fn forward(packet: &[u8], query: &Message, upstream: std::net::Ipv4Addr) -> io::Result<Vec<u8>> {
    let sock = UdpSocket::bind("0.0.0.0:0")?;
    sock.set_read_timeout(Some(Duration::from_secs(2)))?;
    sock.connect((upstream, 53))?;
    sock.send(packet)?;
    let mut buf = [0; 65535];
    let n = sock.recv(&mut buf)?;
    let response = Message::from_vec(&buf[..n]).map_err(io::Error::other)?;
    if response.id() != query.id()
        || response.message_type() != MessageType::Response
        || response.queries() != query.queries()
    {
        return Err(io::Error::other("Invalid DNS response"));
    }
    Ok(buf[..n].to_vec())
}
#[test]
fn blocked_wire_request() {
    use hickory_proto::{
        op::Query,
        rr::{Name, RecordType},
    };
    let state = Arc::new(Mutex::new(Engine::new(
        crate::engine::Config::load(Path::new("/nonexistent"))
            .unwrap()
            .policy()
            .unwrap(),
    )));
    let mut q = Message::new();
    q.set_id(42).add_query(Query::query(
        Name::from_ascii("ads.doubleclick.net.").unwrap(),
        RecordType::A,
    ));
    let reply = Message::from_vec(&answer(&q.to_vec().unwrap(), &state).unwrap()).unwrap();
    assert_eq!(reply.id(), 42);
    assert_eq!(reply.response_code(), ResponseCode::NXDomain);
    assert_eq!(state.lock().unwrap().dns_block, 1);
}

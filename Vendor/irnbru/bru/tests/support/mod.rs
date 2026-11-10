use std::{
    io::{Read, Write},
    net::{TcpListener, TcpStream},
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::JoinHandle,
};

pub struct BottleServer {
    pub url: String,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}
impl BottleServer {
    pub fn new(directory: PathBuf) -> Self {
        std::fs::create_dir_all(&directory).unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        let thread = std::thread::spawn(move || {
            std::thread::scope(|scope| {
                for connection in listener.incoming() {
                    if stopped.load(Ordering::SeqCst) {
                        break;
                    }
                    let directory = &directory;
                    let stopped = &stopped;
                    scope.spawn(move || {
                        let mut connection = connection.unwrap();
                        connection
                            .set_read_timeout(Some(std::time::Duration::from_secs(5)))
                            .unwrap();
                        let mut request = [0; 4096];
                        let n = connection.read(&mut request).unwrap();
                        let request = String::from_utf8_lossy(&request[..n]);
                        let path = request
                            .split_whitespace()
                            .nth(1)
                            .unwrap()
                            .trim_start_matches('/');
                        let body = std::fs::read(directory.join(path)).unwrap();
                        let _ = write!(
                            connection,
                            "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                            body.len()
                        );
                        let hold = if directory.join("hold").exists() {
                            directory.join("hold")
                        } else {
                            directory.join(format!("hold-{path}"))
                        };
                        if request.starts_with("GET ") && hold.exists() {
                            let _ = connection.write_all(&body[..body.len() / 2]);
                            std::fs::write(directory.join("get-started"), b"").unwrap();
                            while hold.exists() && !stopped.load(Ordering::SeqCst) {
                                std::thread::sleep(std::time::Duration::from_millis(10));
                            }
                            let _ = connection.write_all(&body[body.len() / 2..]);
                        } else if !request.starts_with("HEAD ") {
                            let _ = connection.write_all(&body);
                        }
                    });
                }
            })
        });
        Self {
            url,
            stop,
            thread: Some(thread),
        }
    }
}
impl Drop for BottleServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        let _ = TcpStream::connect(self.url.trim_start_matches("http://"));
        self.thread.take().unwrap().join().unwrap();
    }
}

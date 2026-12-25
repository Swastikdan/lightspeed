// Paired Android connections authenticate the exact certificate fingerprint
// enrolled out-of-band. rustls still verifies possession of its private key.
use rustls::{
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    crypto::{verify_tls12_signature, verify_tls13_signature, WebPkiSupportedAlgorithms},
    pki_types::{CertificateDer, ServerName, UnixTime},
    ClientConfig, ClientConnection, DigitallySignedStruct, Error, SignatureScheme, StreamOwned,
};
use sha2::{Digest, Sha256};
use std::{
    ffi::{c_char, CStr},
    io::{Read, Write},
    net::{IpAddr, Shutdown, TcpStream},
    sync::{Arc, Mutex},
    time::Duration,
};

#[derive(Debug)]
pub(crate) struct Pin {
    pub(crate) expected: String,
    pub(crate) algorithms: WebPkiSupportedAlgorithms,
}

impl ServerCertVerifier for Pin {
    fn verify_server_cert(
        &self,
        leaf: &CertificateDer<'_>,
        _: &[CertificateDer<'_>],
        _: &ServerName<'_>,
        _: &[u8],
        _: UnixTime,
    ) -> Result<ServerCertVerified, Error> {
        if format!("{:X}", Sha256::digest(leaf.as_ref())) != self.expected {
            return Err(Error::General("Peer certificate changed".into()));
        }
        Ok(ServerCertVerified::assertion())
    }
    fn verify_tls12_signature(
        &self,
        msg: &[u8],
        cert: &CertificateDer<'_>,
        sig: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        verify_tls12_signature(msg, cert, sig, &self.algorithms)
    }
    fn verify_tls13_signature(
        &self,
        msg: &[u8],
        cert: &CertificateDer<'_>,
        sig: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        verify_tls13_signature(msg, cert, sig, &self.algorithms)
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.algorithms.supported_schemes()
    }
}

struct Channel {
    stream: StreamOwned<ClientConnection, TcpStream>,
    pending: usize,
}
pub struct Phone {
    channel: Mutex<Channel>,
    interrupt: TcpStream,
}

fn open(ip: IpAddr, pin: &str, ms: u32) -> Option<Phone> {
    if pin.len() != 64 || !pin.bytes().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    let provider = rustls::crypto::ring::default_provider();
    let verifier = Pin {
        expected: pin.to_ascii_uppercase(),
        algorithms: provider.signature_verification_algorithms,
    };
    let config = ClientConfig::builder_with_provider(Arc::new(provider))
        .with_safe_default_protocol_versions()
        .ok()?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    let mut conn =
        ClientConnection::new(Arc::new(config), ServerName::IpAddress(ip.into())).ok()?;
    let limit = Duration::from_millis(ms.into());
    let mut socket = TcpStream::connect_timeout(&(ip, 48371).into(), limit).ok()?;
    socket.set_nodelay(true).ok()?;
    socket.set_read_timeout(Some(limit)).ok()?;
    socket.set_write_timeout(Some(limit)).ok()?;
    while conn.is_handshaking() {
        conn.complete_io(&mut socket).ok()?;
    }
    Some(Phone {
        interrupt: socket.try_clone().ok()?,
        channel: Mutex::new(Channel {
            stream: StreamOwned::new(conn, socket),
            pending: 0,
        }),
    })
}

/// # Safety
/// host and pin are NUL-terminated UTF-8. Retain the returned handle through all IO.
#[no_mangle]
pub unsafe extern "C" fn ls_tls_open(
    host: *const c_char,
    pin: *const c_char,
    ms: u32,
) -> *mut Phone {
    if host.is_null() || pin.is_null() {
        return std::ptr::null_mut();
    }
    let result = (|| {
        open(
            CStr::from_ptr(host).to_str().ok()?.parse().ok()?,
            CStr::from_ptr(pin).to_str().ok()?,
            ms,
        )
    })();
    result.map_or(std::ptr::null_mut(), |p| Box::into_raw(Box::new(p)))
}

/// # Safety
/// The handle is live. Inputs are readable for their respective lengths.
/// Each request must consume its response before sending another.
#[no_mangle]
pub unsafe extern "C" fn ls_tls_request(
    p: *const Phone,
    frame: *const u8,
    n: usize,
    data: *const u8,
    len: usize,
    ms: u32,
) -> i32 {
    let Some(phone) = p.as_ref() else {
        return i32::MIN;
    };
    let request = || {
        if frame.is_null() || !(5..=98308).contains(&n) || (len > 0 && data.is_null()) {
            return None;
        }
        let mut c = phone.channel.lock().ok()?;
        if c.pending != 0 {
            return None;
        }
        let timeout = Some(Duration::from_millis(ms.into()));
        c.stream.sock.set_read_timeout(timeout).ok()?;
        c.stream.sock.set_write_timeout(timeout).ok()?;
        c.stream
            .write_all(std::slice::from_raw_parts(frame, n))
            .ok()?;
        if len > 0 {
            c.stream
                .write_all(std::slice::from_raw_parts(data, len))
                .ok()?;
        }
        c.stream.flush().ok()?;
        let mut header = [0; 4];
        c.stream.read_exact(&mut header).ok()?;
        let length = i32::from_be_bytes(header);
        if crate::phone::ls_response_valid(length) == 0 {
            return None;
        }
        c.pending = length.unsigned_abs() as usize;
        Some(length)
    };
    request().unwrap_or_else(|| {
        ls_tls_cancel(p);
        i32::MIN
    })
}

/// # Safety
/// out points to len initialized writable bytes. The handle is live.
#[no_mangle]
pub unsafe extern "C" fn ls_tls_body(p: *const Phone, out: *mut u8, len: usize) -> u8 {
    let Some(phone) = p.as_ref() else {
        return 0;
    };
    let Ok(mut c) = phone.channel.lock() else {
        return 0;
    };
    if c.pending != len
        || out.is_null()
        || c.stream
            .read_exact(std::slice::from_raw_parts_mut(out, len))
            .is_err()
    {
        ls_tls_cancel(p);
        return 0;
    }
    c.pending = 0;
    1
}

/// # Safety
/// May run concurrently with IO, but not with free.
#[no_mangle]
pub unsafe extern "C" fn ls_tls_cancel(p: *const Phone) {
    if let Some(phone) = p.as_ref() {
        let _ = phone.interrupt.shutdown(Shutdown::Both);
    }
}

/// # Safety
/// Called once after the last user of this handle returns.
#[no_mangle]
pub unsafe extern "C" fn ls_tls_free(p: *mut Phone) {
    if !p.is_null() {
        drop(Box::from_raw(p));
    }
}

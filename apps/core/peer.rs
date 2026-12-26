// TLS 1.3 over a host-provided byte stream. Identity keys never leave the device.
// Pair approval and remembered grants are checked separately by the receiver.
use rustls::{
    client::danger::HandshakeSignatureValid,
    crypto::{verify_tls13_signature, WebPkiSupportedAlgorithms},
    pki_types::{CertificateDer, PrivateSec1KeyDer, ServerName, UnixTime},
    server::danger::{ClientCertVerified, ClientCertVerifier},
    ClientConfig, ClientConnection, Connection, DigitallySignedStruct, DistinguishedName, Error,
    ServerConfig, ServerConnection, SignatureScheme,
};
use sha2::{Digest, Sha256};
use std::{
    io::{ErrorKind, Read, Write},
    sync::Arc,
};

#[derive(Debug)]
struct Incoming(WebPkiSupportedAlgorithms);
impl ClientCertVerifier for Incoming {
    fn root_hint_subjects(&self) -> &[DistinguishedName] {
        &[]
    }
    fn verify_client_cert(
        &self,
        _: &CertificateDer<'_>,
        chain: &[CertificateDer<'_>],
        _: UnixTime,
    ) -> Result<ClientCertVerified, Error> {
        // A new peer has no CA or stored pin. Require a single identity and let
        // CertificateVerify prove ownership before computing its ID and comparison code.
        if !chain.is_empty() {
            return Err(Error::General("Unexpected certificate chain".into()));
        }
        Ok(ClientCertVerified::assertion())
    }
    fn verify_tls12_signature(
        &self,
        _: &[u8],
        _: &CertificateDer<'_>,
        _: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        Err(Error::General("Nearby requires TLS 1.3".into()))
    }
    fn verify_tls13_signature(
        &self,
        msg: &[u8],
        cert: &CertificateDer<'_>,
        sig: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        verify_tls13_signature(msg, cert, sig, &self.0)
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.0.supported_schemes()
    }
}

fn connect(cert: &[u8], key: &[u8], pin: Option<&[u8]>) -> Option<Connection> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let algorithms = provider.signature_verification_algorithms;
    let chain = vec![CertificateDer::from(cert.to_vec())];
    let key = PrivateSec1KeyDer::from(key.to_vec()).into();
    let mut conn = if let Some(pin) = pin {
        let id = std::str::from_utf8(pin).ok()?;
        if !crate::nearby::id(id) {
            return None;
        }
        let verifier = crate::tls::Pin {
            expected: id.to_ascii_uppercase(),
            algorithms,
        };
        let mut config = ClientConfig::builder_with_provider(provider)
            .with_protocol_versions(&[&rustls::version::TLS13])
            .ok()?
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(verifier))
            .with_client_auth_cert(chain, key)
            .ok()?;
        config.resumption = rustls::client::Resumption::disabled();
        config.enable_sni = false;
        Connection::Client(
            ClientConnection::new(
                Arc::new(config),
                ServerName::try_from("nearby.invalid").ok()?,
            )
            .ok()?,
        )
    } else {
        let mut config = ServerConfig::builder_with_provider(provider)
            .with_protocol_versions(&[&rustls::version::TLS13])
            .ok()?
            .with_client_cert_verifier(Arc::new(Incoming(algorithms)))
            .with_single_cert(chain, key)
            .ok()?;
        config.send_tls13_tickets = 0;
        Connection::Server(ServerConnection::new(Arc::new(config)).ok()?)
    };
    conn.set_buffer_limit(Some(512 * 1024));
    Some(conn)
}

/// # Safety
/// DER inputs must be readable for their lengths. pin is null for a listener,
/// otherwise a readable 64-byte lowercase SHA-256 fingerprint.
#[no_mangle]
pub unsafe extern "C" fn ls_peer_new(
    cert: *const u8,
    n: usize,
    key: *const u8,
    k: usize,
    pin: *const u8,
) -> *mut Connection {
    if cert.is_null() || key.is_null() || n > 65536 || k > 65536 {
        return std::ptr::null_mut();
    }
    connect(
        std::slice::from_raw_parts(cert, n),
        std::slice::from_raw_parts(key, k),
        (!pin.is_null()).then(|| std::slice::from_raw_parts(pin, 64)),
    )
    .map_or(std::ptr::null_mut(), |c| Box::into_raw(Box::new(c)))
}

/// # Safety
/// A single serialized owner supplies a live handle and initialized buffer.
/// Returns the number consumed/produced. Negative means terminate this connection.
#[no_mangle]
pub unsafe extern "C" fn ls_peer_io(
    handle: *mut Connection,
    op: u32,
    buf: *mut u8,
    len: usize,
) -> i32 {
    if handle.is_null() || buf.is_null() || len == 0 || len > i32::MAX as usize {
        return -1;
    }
    let c = &mut *handle;
    // Input operations borrow immutable slices, including Swift Data storage.
    if op == 0 {
        let bytes = std::slice::from_raw_parts(buf, len);
        return match c.read_tls(&mut &bytes[..]) {
            Ok(n) if n > 0 && c.process_new_packets().is_ok() => n as i32,
            _ => -1,
        };
    }
    if op == 3 {
        if c.is_handshaking() {
            return -1;
        }
        return c
            .writer()
            .write(std::slice::from_raw_parts(buf, len))
            .map_or(-1, |n| n as i32);
    }
    let bytes = std::slice::from_raw_parts_mut(buf, len);
    match op {
        1 => {
            if c.wants_write() {
                c.write_tls(&mut &mut bytes[..]).map_or(-1, |n| n as i32)
            } else {
                0
            }
        }
        2 if !c.is_handshaking() => match c.reader().read(bytes) {
            Ok(0) => -1,
            Ok(n) => n as i32,
            Err(e) if e.kind() == ErrorKind::WouldBlock => 0,
            _ => -1,
        },
        4 if len == 68 => {
            if c.is_handshaking() || c.wants_write() {
                return 0;
            }
            let Some([leaf]) = c.peer_certificates() else {
                return -1;
            };
            let Ok(material) = c.export_keying_material([0u8; 4], b"lightspeed-nearby-1", None)
            else {
                return -1;
            };
            bytes[..64].copy_from_slice(format!("{:x}", Sha256::digest(leaf.as_ref())).as_bytes());
            bytes[64..].copy_from_slice(&material);
            68
        }
        _ => -1,
    }
}

/// # Safety
/// Release once on the channel's owning thread, after the final IO operation.
#[no_mangle]
pub unsafe extern "C" fn ls_peer_free(handle: *mut Connection) {
    if !handle.is_null() {
        drop(Box::from_raw(handle));
    }
}

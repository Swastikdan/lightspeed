// Read one bounded offer from stdin. No network, file writes or persisted grants.
use std::io::{self, Read};
use transfer::nearby::Offer;

fn main() -> Result<(), &'static str> {
    let sender = std::env::args()
        .nth(1)
        .ok_or("usage: nearby-check SENDER_ID < offer.json")?;
    let mut data = Vec::new();
    io::stdin()
        .take((16 << 20) + 1)
        .read_to_end(&mut data)
        .map_err(|_| "could not read offer")?;
    if data.len() > 16 << 20 {
        return Err("offer too large");
    }
    let offer: Offer = serde_json::from_slice(&data).map_err(|_| "invalid offer JSON")?;
    println!(
        "{}",
        offer.receipt(&sender).ok_or("invalid sender or offer")?
    );
    Ok(())
}

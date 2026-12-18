use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use tokio::io::{AsyncBufReadExt, BufReader};
use zenlink_apple::hid::{char_usage, Cmd, Hid};
use zenlink_apple::link::{self, Link};
use zenlink_apple::{mirror, wifi};

#[derive(Serialize)]
struct ProbeUsbDevice {
    udid: String,
    paired: bool,
    name: String,
    version: String,
    ipad: bool,
}

#[derive(Serialize)]
struct ProbeOutput {
    usb: Vec<ProbeUsbDevice>,
    wifi_paired_udids: Vec<String>,
    wifi_online_udids: Vec<String>,
}

#[derive(Deserialize)]
struct HidCommand {
    cmd: String,
    contact: Option<bool>,
    u: Option<f32>,
    v: Option<f32>,
    u1: Option<f32>,
    v1: Option<f32>,
    u2: Option<f32>,
    v2: Option<f32>,
    usages: Option<Vec<u8>>,
    text: Option<String>,
    name: Option<String>,
}

fn emit_json(val: serde_json::Value) {
    println!("{val}");
}

fn to_u16_coord(t: f32) -> u16 {
    let c = t.clamp(0.0, 1.0);
    (c * 65535.0).round() as u16
}

async fn cmd_probe() -> Result<(), String> {
    let usb_raw = link::usb_devices().await.unwrap_or_default();
    let mut usb = Vec::new();
    for (udid, paired) in usb_raw {
        let info = if paired {
            link::info(&udid).await.unwrap_or_default()
        } else {
            Default::default()
        };
        usb.push(ProbeUsbDevice {
            udid,
            paired,
            name: if info.name.is_empty() {
                "iPhone / iPad".into()
            } else {
                info.name
            },
            version: info.version,
            ipad: info.device_class.eq_ignore_ascii_case("iPad"),
        });
    }

    let records = wifi::record_dir()
        .map(|d| wifi::records(&d))
        .unwrap_or_default();
    let wifi_paired_udids: Vec<String> = records.iter().map(|r| r.udid.clone()).collect();
    let online = if records.is_empty() {
        Vec::new()
    } else {
        wifi::browse(&records, Duration::from_millis(1600))
            .await
            .unwrap_or_default()
    };
    let wifi_online_udids: Vec<String> = online.into_iter().map(|f| f.udid).collect();
    let out = ProbeOutput {
        usb,
        wifi_paired_udids,
        wifi_online_udids,
    };
    println!("{}", serde_json::to_string(&out).map_err(|e| e.to_string())?);
    Ok(())
}

async fn cmd_prepare_wifi(udid: &str) -> Result<(), String> {
    emit_json(serde_json::json!({"event":"status","message":"Connecting to iPhone over USB..."}));
    let info = link::info(udid).await?;
    let mut l = Link::usb(udid).await?;
    emit_json(serde_json::json!({"event":"status","message":"Checking Developer Mode & Disk Image..."}));
    l.ensure_ddi(&info.version, |msg| {
        emit_json(serde_json::json!({"event":"status","message": msg}));
    })
    .await?;
    emit_json(serde_json::json!({"event":"status","message":"Enabling Wi-Fi RemotePairing..."}));
    let paired = wifi::prepare(udid).await?;
    emit_json(serde_json::json!({
        "event":"prepared",
        "ok": paired,
        "udid": udid,
        "name": info.name,
        "version": info.version,
        "message": if paired {
            "Wi-Fi Mouse & Keyboard paired! You can unplug the USB cable now."
        } else {
            "USB ready (RemotePairing record not written; check iOS 17+)."
        }
    }));
    Ok(())
}

async fn cmd_session(use_wifi: bool, target_udid: Option<String>) -> Result<(), String> {
    let mut l: Link;
    let mut is_ipad = false;
    let udid_used: String;

    if use_wifi {
        let dir = wifi::record_dir().ok_or("No Wi-Fi pairing record directory")?;
        let records = wifi::records(&dir);
        if records.is_empty() {
            return Err("No paired iPhone/iPad found. Connect USB cable once and click 'Enable Wi-Fi Mouse & Keyboard'.".into());
        }
        emit_json(serde_json::json!({"event":"status","message":"Scanning Wi-Fi for paired iPhone/iPad..."}));
        let found = wifi::browse(&records, Duration::from_secs(4)).await?;
        let target = if let Some(u) = target_udid.as_deref() {
            found.into_iter().find(|f| f.udid == u)
        } else {
            found.into_iter().next()
        }
        .ok_or("Paired iPhone/iPad not seen on same Wi-Fi yet (keep screen awake & on same Wi-Fi).")?;
        let rec = records
            .iter()
            .find(|r| r.udid == target.udid)
            .ok_or("Missing pairing record")?;
        udid_used = target.udid.clone();
        l = Link::wifi(target.addr, rec).await?;
        if let Ok(info) = l.info().await {
            is_ipad = info.device_class.eq_ignore_ascii_case("iPad");
        }
    } else {
        let udid = match target_udid {
            Some(u) => u,
            None => link::usb_devices()
                .await?
                .into_iter()
                .find(|(_, paired)| *paired)
                .map(|(u, _)| u)
                .ok_or("No trusted USB iPhone/iPad connected")?,
        };
        udid_used = udid.clone();
        let info = link::info(&udid).await?;
        is_ipad = info.device_class.eq_ignore_ascii_case("iPad");
        l = Link::usb(&udid).await?;
        l.ensure_ddi(&info.version, |msg| {
            emit_json(serde_json::json!({"event":"status","message": msg}));
        })
        .await?;
    }

    if !l.display_offered() {
        return Err("CoreDevice Display/HID service unavailable. Ensure Developer Mode is ON and cable was paired once.".into());
    }

    let mut hid = Hid::new(l.adapter.clone(), l.rsd.clone(), is_ipad);
    let stop_flag = Arc::new(AtomicBool::new(false));
    let stop_bg = stop_flag.clone();
    // Hold DisplayService stream open (gate_only=true for iOS 17-26 Hybrid Control) so CoreDevice HID stays active
    // without requesting keyframes every 200ms (which would starve AirPlay over Wi-Fi).
    let key_flag = Arc::new(AtomicBool::new(false));
    // Run on a dedicated current-thread runtime to avoid Tokio multi-thread Send/HRTB lifetime bounds on RsdService.
    let stream_thread = std::thread::spawn(move || {
        if let Ok(rt) = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
        {
            rt.block_on(async move {
                let _ = mirror::stream(
                    &mut l,
                    &key_flag,
                    true,
                    |_| !stop_bg.load(Ordering::Relaxed),
                    |_| {},
                )
                .await;
            });
        }
    });

    emit_json(serde_json::json!({
        "event":"ready",
        "udid": udid_used,
        "wifi": use_wifi,
        "ipad": is_ipad
    }));

    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    while let Ok(Some(line)) = lines.next_line().await {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let Ok(c) = serde_json::from_str::<HidCommand>(trimmed) else {
            continue;
        };
        match c.cmd.as_str() {
            "quit" => break,
            "touch" => {
                let contact = c.contact.unwrap_or(true);
                let x = to_u16_coord(c.u.unwrap_or(0.5));
                let y = to_u16_coord(c.v.unwrap_or(0.5));
                if let Err(e) = hid.run(Cmd::Touch { contact, x, y }).await {
                    emit_json(serde_json::json!({"event":"warn","message":e}));
                }
            }
            "swipe" => {
                let u1 = c.u1.unwrap_or(0.5);
                let v1 = c.v1.unwrap_or(0.5);
                let u2 = c.u2.unwrap_or(0.5);
                let v2 = c.v2.unwrap_or(0.5);
                let _ = hid
                    .run(Cmd::Touch {
                        contact: true,
                        x: to_u16_coord(u1),
                        y: to_u16_coord(v1),
                    })
                    .await;
                for i in 1..=5 {
                    let t = i as f32 / 5.0;
                    let _ = hid
                        .run(Cmd::Touch {
                            contact: true,
                            x: to_u16_coord(u1 + (u2 - u1) * t),
                            y: to_u16_coord(v1 + (v2 - v1) * t),
                        })
                        .await;
                }
                let _ = hid
                    .run(Cmd::Touch {
                        contact: false,
                        x: to_u16_coord(u2),
                        y: to_u16_coord(v2),
                    })
                    .await;
            }
            "keys" => {
                let usages = c.usages.unwrap_or_default();
                let _ = hid.run(Cmd::Keys(usages)).await;
            }
            "text" => {
                if let Some(txt) = c.text {
                    for ch in txt.chars() {
                        if let Some((u, shift)) = char_usage(ch) {
                            let rep = if shift { vec![0xE1, u] } else { vec![u] };
                            let _ = hid.run(Cmd::Keys(rep)).await;
                            let _ = hid.run(Cmd::Keys(Vec::new())).await;
                        }
                    }
                }
            }
            "button" => {
                if let Some(name) = c.name {
                    let b: Option<&'static str> = match name.as_str() {
                        "home" => Some("home"),
                        "lock" => Some("lock"),
                        "eject" => Some("eject"),
                        "brightness-down" => Some("brightness-down"),
                        "brightness-up" => Some("brightness-up"),
                        "volume-up" => Some("volume-up"),
                        "volume-down" => Some("volume-down"),
                        _ => None,
                    };
                    if let Some(btn) = b {
                        let _ = hid.run(Cmd::Button(btn)).await;
                    }
                }
            }
            "action" => {
                if let Some(name) = c.name {
                    let text = c.text.unwrap_or_default();
                    match hid.run(Cmd::Action { name, text }).await {
                        Ok(note) if !note.is_empty() => {
                            emit_json(serde_json::json!({"event":"note","message":note}));
                        }
                        Err(e) => {
                            emit_json(serde_json::json!({"event":"warn","message":e}));
                        }
                        _ => {}
                    }
                }
            }
            _ => {}
        }
    }

    stop_flag.store(true, Ordering::Relaxed);
    drop(stream_thread);
    Ok(())
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    let res = match args.get(1).map(String::as_str) {
        Some("probe") => cmd_probe().await,
        Some("prepare-wifi") => match args.get(2) {
            Some(udid) => cmd_prepare_wifi(udid).await,
            None => Err("Usage: raylink-apple-hid prepare-wifi <udid>".into()),
        },
        Some("session") => {
            let mut use_wifi = true;
            let mut udid = None;
            for a in args.iter().skip(2) {
                if a == "--usb" {
                    use_wifi = false;
                } else if a == "--wifi" {
                    use_wifi = true;
                } else {
                    udid = Some(a.clone());
                }
            }
            cmd_session(use_wifi, udid).await
        }
        _ => Err("Usage: raylink-apple-hid <probe|prepare-wifi <udid>|session [--wifi|--usb] [udid]>".into()),
    };
    if let Err(e) = res {
        emit_json(serde_json::json!({"event":"error","message":e}));
        std::process::exit(1);
    }
}

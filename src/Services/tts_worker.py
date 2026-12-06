"""Kokoro-82M 本地朗读 worker。

由灵动岛 App 以常驻子进程方式启动，走一行一个 JSON 的协议：
    {"text": "...", "out": "/tmp/x.wav", "voice": "zf_xiaobei", "speed": 1.0}
    -> {"ok": true, "path": "/tmp/x.wav"}   或   {"ok": false, "error": "..."}

模型加载一次，之后每句话只跑一次推理。中文用 misaki 的拼音音素（Kokoro 的 zh 声线
就是按这套音素训练的），英文直接交给 espeak 音素化；两样都没有时退回 espeak 的 cmn。
"""

import json
import os
import re
import sys
import traceback

BASE = os.path.dirname(os.path.abspath(__file__))
MODEL = os.path.join(BASE, "kokoro-v1.0.onnx")
VOICES = os.path.join(BASE, "voices-v1.0.bin")

HAN = re.compile(r"[\u3400-\u9fff]")


def log(msg):
    sys.stderr.write(str(msg) + "\n")
    sys.stderr.flush()


def main():
    from kokoro_onnx import Kokoro
    import soundfile as sf

    kokoro = Kokoro(MODEL, VOICES)
    log("KOKORO_READY")

    zh_g2p = None
    try:
        from misaki import zh as misaki_zh
        zh_g2p = misaki_zh.ZHG2P()
        log("ZH_G2P_MISAKI")
    except Exception as exc:  # 没有 misaki 就退回 espeak 的 cmn
        log("ZH_G2P_FALLBACK %s" % exc)

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except Exception:
            continue
        out = req.get("out")
        text = (req.get("text") or "").strip()
        voice = req.get("voice") or "zf_xiaobei"
        speed = float(req.get("speed") or 1.0)
        if not text or not out:
            print(json.dumps({"ok": False, "error": "empty"}), flush=True)
            continue
        try:
            if HAN.search(text) and zh_g2p is not None:
                phonemes = zh_g2p(text)
                audio, rate = kokoro.create(
                    phonemes, voice=voice, speed=speed, is_phonemes=True, lang="en-us"
                )
            elif HAN.search(text):
                audio, rate = kokoro.create(text, voice=voice, speed=speed, lang="cmn")
            else:
                audio, rate = kokoro.create(text, voice=voice, speed=speed, lang="en-us")
            sf.write(out, audio, rate)
            print(json.dumps({"ok": True, "path": out, "seconds": len(audio) / rate}), flush=True)
        except Exception as exc:
            log(traceback.format_exc())
            print(json.dumps({"ok": False, "error": str(exc)[:200]}), flush=True)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        log(traceback.format_exc())
        sys.exit(1)

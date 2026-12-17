#!/bin/bash
set -euo pipefail
models=${1:?Pass the model directory}
(
    cd "$models"
    shasum -a 256 -c <<'HASHES'
0545ad0c500015477b4fbef004810d8d1ba6aca5ccc7cbcde1dc9c7ba9556b05  gradium_phonon/phonon-31m-en-q8_0.gguf
f739e8c4c76ee7f92e7c94a82002748c8cd22e99582ac49f7b9b94cd63786e18  gradium_phonon/default-voice.safetensors
3f71cf6a51f93c2f2e554e98970a3f49fb9a98d0c64bed5a815e65be3d2ff588  pocket_tts/pocket-tts-english-q8_0.gguf
69c32db63ca56843d994f81f343f62e0bf2d73f7e4c9bc73e44bb1110b1d8845  pocket_tts/embeddings/alba.safetensors
HASHES
    if [[ -f pocket_tts/embeddings/anna.safetensors ]]; then
        echo '5ea82f78db006c9fd34e32ddd5aae82674b5b32646097977436458d00af80dfa  pocket_tts/embeddings/anna.safetensors' | shasum -a 256 -c -
    fi
)

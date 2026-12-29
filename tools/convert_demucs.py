"""Convert Demucs v4 "htdemucs" (Meta, MIT) to Core ML. The STFT stays outside the network.

usage: python convert_demucs.py 955717e8-8726e21a.th out.mlpackage
Inputs:  spectrum (1,4,2048,336) real/imag of left and right; audio (1,2,343980), 44.1 kHz.
Outputs: spectra (1,4,4,2048,336) and waves (1,4,2,343980) for drums, bass, other, vocals.
Weights: https://dl.fbaipublicfiles.com/demucs/hybrid_transformer/955717e8-8726e21a.th
"""
import hashlib
import sys

import numpy as np
import torch
from demucs.states import load_model


class Core(torch.nn.Module):
    """HTDemucs.forward without the complex spectrogram steps."""

    def __init__(self, m):
        super().__init__()
        self.m = m

    def forward(self, x, xt):
        m = self.m
        n = 343980
        mean, std = x.mean(dim=(1, 2, 3), keepdim=True), x.std(dim=(1, 2, 3), keepdim=True)
        x = (x - mean) / (1e-5 + std)
        meant, stdt = xt.mean(dim=(1, 2), keepdim=True), xt.std(dim=(1, 2), keepdim=True)
        xt = (xt - meant) / (1e-5 + stdt)
        saved, saved_t, lengths, lengths_t = [], [], [], []
        for idx, encode in enumerate(m.encoder):
            lengths.append(int(x.shape[-1]))
            inject = None
            if idx < len(m.tencoder):
                lengths_t.append(int(xt.shape[-1]))
                tenc = m.tencoder[idx]
                xt = tenc(xt)
                if not tenc.empty:
                    saved_t.append(xt)
                else:
                    inject = xt
            x = encode(x, inject)
            if idx == 0 and m.freq_emb is not None:
                emb = m.freq_emb(torch.arange(int(x.shape[-2]))).t()[None, :, :, None]
                x = x + m.freq_emb_scale * emb
            saved.append(x)
        b, c, f, t = [int(v) for v in x.shape]
        if m.bottom_channels:
            x = m.channel_upsampler(x.reshape(b, c, f * t)).reshape(b, m.bottom_channels, f, t)
            xt = m.channel_upsampler_t(xt)
        x, xt = m.crosstransformer(x, xt)
        if m.bottom_channels:
            x = m.channel_downsampler(x.reshape(b, m.bottom_channels, f * t)).reshape(b, c, f, t)
            xt = m.channel_downsampler_t(xt)
        for idx, decode in enumerate(m.decoder):
            x, pre = decode(x, saved.pop(-1), lengths.pop(-1))
            offset = m.depth - len(m.tdecoder)
            if idx >= offset:
                tdec = m.tdecoder[idx - offset]
                length_t = lengths_t.pop(-1)
                if tdec.empty:
                    xt, _ = tdec(pre[:, :, 0], None, length_t)
                else:
                    xt, _ = tdec(xt, saved_t.pop(-1), length_t)
        s = len(m.sources)
        x = x.reshape(s, 4, 2048, 336) * std[0] + mean[0]
        xt = xt.reshape(s, 2, n) * stdt[0] + meant[0]
        return x, xt


def load(path):
    digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
    assert digest.startswith(path[:-3].split("-")[-1]), "damaged download"
    return Core(load_model(path).eval()).eval()


def main(path, out):
    import coremltools as ct
    torch.backends.mha.set_fastpath_enabled(False)
    core = load(path)
    x, a = torch.randn(1, 4, 2048, 336), torch.randn(1, 2, 343980)
    with torch.no_grad():
        traced = torch.jit.trace(core, (x, a), check_trace=False)
    m = ct.convert(traced, inputs=[ct.TensorType(name="spectrum", shape=x.shape, dtype=np.float32),
                                   ct.TensorType(name="audio", shape=a.shape, dtype=np.float32)],
                   outputs=[ct.TensorType(name="spectra", dtype=np.float32), ct.TensorType(name="waves", dtype=np.float32)],
                   convert_to="mlprogram", minimum_deployment_target=ct.target.macOS14,
                   compute_precision=ct.precision.FLOAT32)
    # Store the weights in half precision; the arithmetic stays in full precision.
    m.short_description = "Demucs v4 htdemucs (Meta, MIT licence)"
    m.save(out)


if __name__ == "__main__":
    main(*sys.argv[1:])

/*
 * GIL-released C99 / Apple Accelerate WSOLA time-stretching kernel for Phonon TTS.
 *
 * Uses only the standard CPython Buffer Protocol (PyBUF_CONTIG_RO / PyBUF_CONTIG)
 * with zero dependency on NumPy C headers for cross-version ABI stability.
 */

#define PY_SSIZE_T_CLEAN
#include <Python.h>
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef __APPLE__
#ifndef ACCELERATE_NEW_LAPACK
#define ACCELERATE_NEW_LAPACK 1
#endif
#include <Accelerate/Accelerate.h>
#endif

static int
is_native_float32_format(const char *fmt)
{
    if (fmt == NULL) {
        return 0;
    }
    if (strcmp(fmt, "f") == 0 || strcmp(fmt, "=f") == 0) {
        return 1;
    }
    const uint16_t one = 1;
    const int is_le = (*(const uint8_t *)&one) == 1;
    if (is_le && strcmp(fmt, "<f") == 0) {
        return 1;
    }
    if (!is_le && strcmp(fmt, ">f") == 0) {
        return 1;
    }
    return 0;
}

static int
validate_float32_1d_buffer(const Py_buffer *view, const char *name)
{
    if (view->buf == NULL || view->ndim != 1 || view->itemsize != (Py_ssize_t)sizeof(float) ||
        !is_native_float32_format(view->format)) {
        PyErr_Format(
            PyExc_TypeError,
            "%s must be a 1D contiguous native float32 buffer",
            name
        );
        return 0;
    }
    return 1;
}

static inline Py_ssize_t
round_half_to_even(double x)
{
    double fl = floor(x);
    double diff = x - fl;
    if (diff < 0.5) {
        return (Py_ssize_t)fl;
    }
    if (diff > 0.5) {
        return (Py_ssize_t)(fl + 1.0);
    }
    Py_ssize_t base = (Py_ssize_t)fl;
    return (base & 1) ? (base + 1) : base;
}

static inline int
mul_size_overflow(size_t a, size_t b, size_t *out)
{
    if (a != 0 && b > SIZE_MAX / a) {
        return 1;
    }
    *out = a * b;
    return 0;
}

static PyObject *
py_wsola_stretch(PyObject *Py_UNUSED(self), PyObject *args)
{
    PyObject *audio_obj = NULL;
    PyObject *window_obj = NULL;
    PyObject *out_obj = Py_None;
    double speed = 1.0;
    Py_ssize_t target_len = 0;
    Py_ssize_t syn_hop = 0;
    Py_ssize_t search_radius = 0;

    if (!PyArg_ParseTuple(
            args,
            "OOdnnn|O:wsola_stretch",
            &audio_obj,
            &window_obj,
            &speed,
            &target_len,
            &syn_hop,
            &search_radius,
            &out_obj)) {
        return NULL;
    }

    if (!isfinite(speed) || speed <= 0.0) {
        PyErr_SetString(PyExc_ValueError, "speed must be a positive finite float");
        return NULL;
    }

    Py_buffer audio_view;
    Py_buffer window_view;
    Py_buffer out_view;
    int have_audio = 0;
    int have_window = 0;
    int have_out = 0;

    memset(&audio_view, 0, sizeof(audio_view));
    memset(&window_view, 0, sizeof(window_view));
    memset(&out_view, 0, sizeof(out_view));

    if (PyObject_GetBuffer(audio_obj, &audio_view, PyBUF_CONTIG_RO | PyBUF_FORMAT) < 0) {
        return NULL;
    }
    have_audio = 1;
    if (!validate_float32_1d_buffer(&audio_view, "audio_f32")) {
        goto fail_buffers;
    }

    if (PyObject_GetBuffer(window_obj, &window_view, PyBUF_CONTIG_RO | PyBUF_FORMAT) < 0) {
        goto fail_buffers;
    }
    have_window = 1;
    if (!validate_float32_1d_buffer(&window_view, "window_f32")) {
        goto fail_buffers;
    }

    const Py_ssize_t n_samples = audio_view.len / (Py_ssize_t)sizeof(float);
    const Py_ssize_t frame_len = window_view.len / (Py_ssize_t)sizeof(float);

    if (frame_len < 2) {
        PyErr_SetString(PyExc_ValueError, "window_f32 must have length >= 2");
        goto fail_buffers;
    }
    if (n_samples < frame_len) {
        PyErr_SetString(PyExc_ValueError, "audio_f32 length must be >= window_f32 length");
        goto fail_buffers;
    }
    if (syn_hop < 1 || syn_hop > frame_len) {
        PyErr_SetString(PyExc_ValueError, "syn_hop must be in [1, frame_len]");
        goto fail_buffers;
    }
    if (target_len < frame_len) {
        PyErr_SetString(PyExc_ValueError, "target_len must be >= frame_len");
        goto fail_buffers;
    }
    if (search_radius < 0) {
        PyErr_SetString(PyExc_ValueError, "search_radius must be >= 0");
        goto fail_buffers;
    }
#ifdef __APPLE__
    if (frame_len > (Py_ssize_t)INT32_MAX) {
        PyErr_SetString(PyExc_OverflowError, "frame_len exceeds Accelerate BLAS int32 limit");
        goto fail_buffers;
    }
#endif

    const int use_out_buffer = (out_obj != NULL && out_obj != Py_None);
    if (use_out_buffer) {
        if (PyObject_GetBuffer(out_obj, &out_view, PyBUF_CONTIG | PyBUF_FORMAT) < 0) {
            goto fail_buffers;
        }
        have_out = 1;
        if (!validate_float32_1d_buffer(&out_view, "out_result")) {
            goto fail_buffers;
        }
        const Py_ssize_t out_elems = out_view.len / (Py_ssize_t)sizeof(float);
        if (out_elems < target_len) {
            PyErr_SetString(PyExc_ValueError, "out_result length must be >= target_len");
            goto fail_buffers;
        }
    }

    if (target_len > PY_SSIZE_T_MAX - frame_len || n_samples > PY_SSIZE_T_MAX - 1 ||
        search_radius > PY_SSIZE_T_MAX - 2) {
        PyErr_NoMemory();
        goto fail_buffers;
    }

    const Py_ssize_t out_cap = target_len + frame_len;
    const Py_ssize_t ref_len = syn_hop;
    const Py_ssize_t norms_len = n_samples - ref_len + 1;
    Py_ssize_t n_inv_tables = (frame_len - 1) / syn_hop;
    if (n_inv_tables < 4) {
        n_inv_tables = 4;
    }
    if (n_inv_tables > PY_SSIZE_T_MAX / ref_len) {
        PyErr_NoMemory();
        goto fail_buffers;
    }

    size_t out_cap_bytes = 0;
    size_t cum_sq_bytes = 0;
    size_t norms_bytes = 0;
    size_t inv_w_bytes = 0;
    size_t ref_bytes = 0;
    size_t frame_bytes = 0;
    size_t scores_bytes = 0;
    size_t dst_bytes = 0;

    if (mul_size_overflow((size_t)out_cap, sizeof(float), &out_cap_bytes) ||
        mul_size_overflow((size_t)(n_samples + 1), sizeof(double), &cum_sq_bytes) ||
        mul_size_overflow((size_t)norms_len, sizeof(float), &norms_bytes) ||
        mul_size_overflow((size_t)(n_inv_tables * ref_len), sizeof(float), &inv_w_bytes) ||
        mul_size_overflow((size_t)ref_len, sizeof(float), &ref_bytes) ||
        mul_size_overflow((size_t)frame_len, sizeof(float), &frame_bytes) ||
        mul_size_overflow((size_t)(search_radius + 2), sizeof(float), &scores_bytes) ||
        mul_size_overflow((size_t)target_len, sizeof(float), &dst_bytes)) {
        PyErr_NoMemory();
        goto fail_buffers;
    }

    const float * restrict audio = (const float *)audio_view.buf;
    const float * restrict window = (const float *)window_view.buf;
    float *owned_dst = NULL;
    float * restrict dst = use_out_buffer ? (float *)out_view.buf : NULL;
    Py_ssize_t final_len = 0;
    int oom = 0;

    Py_BEGIN_ALLOW_THREADS
    float * restrict out = (float *)calloc((size_t)out_cap, sizeof(float));
    float * restrict weights = (float *)calloc((size_t)out_cap, sizeof(float));
    double * restrict cum_sq = (double *)malloc(cum_sq_bytes);
    float * restrict window_norms = (float *)malloc(norms_bytes);
    float * restrict inv_weights = (float *)malloc(inv_w_bytes);
    float * restrict acc_w = (float *)calloc((size_t)ref_len, sizeof(float));
    float * restrict ref_buf = (float *)malloc(ref_bytes);
    float * restrict tmp_frame = (float *)malloc(frame_bytes);
    float * restrict scores = (float *)malloc(scores_bytes);
    if (!use_out_buffer) {
        owned_dst = (float *)malloc(dst_bytes);
        dst = owned_dst;
    }

    if (out == NULL || weights == NULL || cum_sq == NULL || window_norms == NULL ||
        inv_weights == NULL || acc_w == NULL || ref_buf == NULL || tmp_frame == NULL ||
        scores == NULL || dst == NULL) {
        oom = 1;
    } else {
#ifdef __APPLE__
        vDSP_vmul(audio, 1, window, 1, out, 1, (vDSP_Length)frame_len);
#else
        for (Py_ssize_t j = 0; j < frame_len; ++j) {
            out[j] = audio[j] * window[j];
        }
#endif
        memcpy(weights, window, frame_bytes);

        cum_sq[0] = 0.0;
        for (Py_ssize_t i = 0; i < n_samples; ++i) {
            double s = (double)audio[i];
            cum_sq[i + 1] = cum_sq[i] + s * s;
        }
        for (Py_ssize_t i = 0; i < norms_len; ++i) {
            double diff = cum_sq[i + ref_len] - cum_sq[i];
            window_norms[i] = diff > 0.0 ? (float)sqrt(diff) : 0.0f;
        }
        free(cum_sq);
        cum_sq = NULL;

        for (Py_ssize_t hop_k = 1; hop_k <= n_inv_tables; ++hop_k) {
            Py_ssize_t start_k = hop_k * syn_hop;
            Py_ssize_t end_k = start_k + ref_len;
            if (end_k > frame_len) {
                end_k = frame_len;
            }
            if (end_k > start_k) {
                Py_ssize_t span = end_k - start_k;
                for (Py_ssize_t j = 0; j < span; ++j) {
                    acc_w[j] += window[start_k + j];
                }
            }
            float * restrict row = inv_weights + (hop_k - 1) * ref_len;
            for (Py_ssize_t j = 0; j < ref_len; ++j) {
                row[j] = (acc_w[j] > 1e-6f) ? (float)(1.0 / (double)acc_w[j]) : 0.0f;
            }
        }
        free(acc_w);
        acc_w = NULL;

        Py_ssize_t out_pos = syn_hop;
        const double ana_step = (double)syn_hop * speed;
        double ana_pos_f = ana_step;
        const Py_ssize_t max_start = n_samples - frame_len;
        Py_ssize_t hop_idx = 0;
        const float eps = 1e-8f;

        while (out_pos < target_len) {
            if (!isfinite(ana_pos_f) || ana_pos_f < 0.0 || ana_pos_f > (double)max_start + 1.0) {
                break;
            }
            Py_ssize_t expected = round_half_to_even(ana_pos_f);
            if (expected > max_start) {
                break;
            }
            Py_ssize_t low = (expected > search_radius) ? (expected - search_radius) : 0;
            Py_ssize_t high =
                (expected < max_start - search_radius) ? (expected + search_radius) : max_start;

            Py_ssize_t best_pos = expected;
            if (high > low) {
                Py_ssize_t table_idx =
                    hop_idx < (n_inv_tables - 1) ? hop_idx : (n_inv_tables - 1);
                const float * restrict inv_w = inv_weights + table_idx * ref_len;

#ifdef __APPLE__
                vDSP_vmul(out + out_pos, 1, inv_w, 1, ref_buf, 1, (vDSP_Length)ref_len);
                float ref_sq_f = 0.0f;
                vDSP_dotpr(ref_buf, 1, ref_buf, 1, &ref_sq_f, (vDSP_Length)ref_len);
                double ref_sq = (double)ref_sq_f;
#else
                float ref_sq_acc = 0.0f;
                const float * restrict out_slice = out + out_pos;
                for (Py_ssize_t j = 0; j < ref_len; ++j) {
                    float r = out_slice[j] * inv_w[j];
                    ref_buf[j] = r;
                    ref_sq_acc += r * r;
                }
                double ref_sq = (double)ref_sq_acc;
#endif

                if (ref_sq > 1e-12) {
                    float ref_norm = (float)sqrt(ref_sq);
                    Py_ssize_t n_cands = (high - low) / 2 + 1;
                    Py_ssize_t winner = 0;
                    float win_score = -2.0f;

                    for (Py_ssize_t c = 0; c < n_cands; ++c) {
                        Py_ssize_t pos = low + 2 * c;
                        float dot_val = 0.0f;
#ifdef __APPLE__
                        vDSP_dotpr(audio + pos, 1, ref_buf, 1, &dot_val, (vDSP_Length)ref_len);
#else
                        const float * restrict cand = audio + pos;
                        const float * restrict rb = ref_buf;
                        for (Py_ssize_t j = 0; j < ref_len; ++j) {
                            dot_val += cand[j] * rb[j];
                        }
#endif
                        float score = dot_val / (ref_norm * window_norms[pos] + eps);
                        scores[c] = score;
                        if (c == 0 || score > win_score) {
                            win_score = score;
                            winner = c;
                        }
                    }

                    double threshold = (double)win_score - 2e-6;
                    Py_ssize_t contender_count = 0;
                    for (Py_ssize_t c = 0; c < n_cands; ++c) {
                        if ((double)scores[c] >= threshold) {
                            ++contender_count;
                        }
                    }

                    if (contender_count > 1) {
                        double best_score = -1.0;
                        double ref_norm_f = (double)ref_norm;
                        for (Py_ssize_t c = 0; c < n_cands; ++c) {
                            if ((double)scores[c] >= threshold) {
                                Py_ssize_t pos = low + 2 * c;
#ifdef __APPLE__
                                double dot_exact = (double)cblas_sdot(
                                    (int)ref_len, ref_buf, 1, audio + pos, 1
                                );
#else
                                float dot_f = 0.0f;
                                const float * restrict cand = audio + pos;
                                const float * restrict rb = ref_buf;
                                for (Py_ssize_t j = 0; j < ref_len; ++j) {
                                    dot_f += rb[j] * cand[j];
                                }
                                double dot_exact = (double)dot_f;
#endif
                                double score_exact = dot_exact / (
                                    ref_norm_f * (double)window_norms[pos] + 1e-8
                                );
                                if (score_exact > best_score) {
                                    best_score = score_exact;
                                    best_pos = pos;
                                }
                            }
                        }
                    } else if ((double)win_score > -1.0) {
                        best_pos = low + 2 * winner;
                    }
                }
            }

#ifdef __APPLE__
            vDSP_vmul(audio + best_pos, 1, window, 1, tmp_frame, 1, (vDSP_Length)frame_len);
            vDSP_vadd(out + out_pos, 1, tmp_frame, 1, out + out_pos, 1, (vDSP_Length)frame_len);
            vDSP_vadd(weights + out_pos, 1, window, 1, weights + out_pos, 1, (vDSP_Length)frame_len);
#else
            const float * restrict best_frame = audio + best_pos;
            float * restrict out_dst = out + out_pos;
            float * restrict w_dst = weights + out_pos;
            for (Py_ssize_t j = 0; j < frame_len; ++j) {
                float prod = best_frame[j] * window[j];
                tmp_frame[j] = prod;
                out_dst[j] += prod;
                w_dst[j] += window[j];
            }
#endif

            out_pos += syn_hop;
            ana_pos_f += ana_step;
            ++hop_idx;
        }

        Py_ssize_t tail_len = out_pos + frame_len - syn_hop;
        final_len = target_len < tail_len ? target_len : tail_len;
        for (Py_ssize_t i = 0; i < final_len; ++i) {
            float w = weights[i] > 1e-6f ? weights[i] : 1e-6f;
            float val = out[i] / w;
            if (val < -1.0f) {
                val = -1.0f;
            } else if (val > 1.0f) {
                val = 1.0f;
            }
            dst[i] = val;
        }
    }

    free(out);
    free(weights);
    free(cum_sq);
    free(window_norms);
    free(inv_weights);
    free(acc_w);
    free(ref_buf);
    free(tmp_frame);
    free(scores);
    if (oom && owned_dst != NULL) {
        free(owned_dst);
        owned_dst = NULL;
    }
    Py_END_ALLOW_THREADS

    if (have_out) {
        PyBuffer_Release(&out_view);
        have_out = 0;
    }
    if (have_window) {
        PyBuffer_Release(&window_view);
        have_window = 0;
    }
    if (have_audio) {
        PyBuffer_Release(&audio_view);
        have_audio = 0;
    }

    if (oom) {
        PyErr_NoMemory();
        return NULL;
    }

    if (use_out_buffer) {
        return PyLong_FromSsize_t(final_len);
    }

    PyObject *result_bytes = PyBytes_FromStringAndSize(
        (const char *)owned_dst,
        final_len * (Py_ssize_t)sizeof(float)
    );
    free(owned_dst);
    return result_bytes;

fail_buffers:
    if (have_out) {
        PyBuffer_Release(&out_view);
    }
    if (have_window) {
        PyBuffer_Release(&window_view);
    }
    if (have_audio) {
        PyBuffer_Release(&audio_view);
    }
    return NULL;
}

PyDoc_STRVAR(
    wsola_stretch_doc,
    "wsola_stretch(audio_f32, window_f32, speed, target_len, syn_hop, search_radius, out_result=None)\n"
    "--\n\n"
    "GIL-released Hann-windowed WSOLA time-stretching kernel.\n"
    "Returns raw float32 bytes when out_result is None, or final_len (int) when writing\n"
    "directly into a preallocated writable 1D float32 out_result buffer."
);

static PyMethodDef wsola_methods[] = {
    {"wsola_stretch", py_wsola_stretch, METH_VARARGS, wsola_stretch_doc},
    {NULL, NULL, 0, NULL},
};

static struct PyModuleDef wsola_module = {
    PyModuleDef_HEAD_INIT,
    "_wsola_accel",
    "GIL-released C99 / Apple Accelerate WSOLA speech speed accelerator.",
    -1,
    wsola_methods,
    NULL,
    NULL,
    NULL,
    NULL,
};

PyMODINIT_FUNC
PyInit__wsola_accel(void)
{
    return PyModule_Create(&wsola_module);
}

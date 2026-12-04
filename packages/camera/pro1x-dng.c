/* pro1x-dng — a raw camera frame to a DNG, for the camera app's RAW photos.
 *
 *   pro1x-dng RAW OUT.dng WIDTH HEIGHT STRIDE ORDER BLACK WHITE
 *             GAIN_R GAIN_B  C0 C1 C2 C3 C4 C5 C6 C7 C8  ORIENTATION MODEL
 *
 * RAW: 10-bit packed Bayer (MIPI CSI-2: four pixels in five bytes), rows of
 * STRIDE bytes; ORDER RGGB, GRBG, GBRG or BGGR; BLACK and WHITE in 10-bit
 * units.  The gains and the colour matrix (row major, white balanced camera
 * RGB to linear sRGB) are the frame's ColourGains and ColourCorrectionMatrix:
 * they become AsShotNeutral and ColorMatrix1 (XYZ to camera, D65), so a raw
 * developer starts from the colours the viewfinder showed.  ORIENTATION is
 * the TIFF one (1 upright, 3 turned over, 6 a quarter clockwise, 8 a quarter
 * counterclockwise).  The pixels are stored uncompressed, 16 bits each.
 */

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { BYTE = 1, ASCII = 2, SHORT = 3, LONG = 4, RATIONAL = 5, SRATIONAL = 10 };

struct entry {
	uint16_t tag, type;
	uint32_t count;
	uint8_t data[128];	/* the value, or the bytes to place after the IFD */
	uint32_t size;
};

static struct entry entries[40];
static int nentries;

static struct entry *add(uint16_t tag, uint16_t type, uint32_t count)
{
	static const int unit[] = { 0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8 };
	struct entry *e = &entries[nentries++];
	memset(e, 0, sizeof *e);
	e->tag = tag;
	e->type = type;
	e->count = count;
	e->size = unit[type] * count;
	return e;
}

static void put16(uint8_t *p, uint16_t v) { p[0] = v; p[1] = v >> 8; }
static void put32(uint8_t *p, uint32_t v) { put16(p, v); put16(p + 2, v >> 16); }

static void add_short(uint16_t tag, int n, const uint16_t *v)
{
	struct entry *e = add(tag, SHORT, n);
	for (int i = 0; i < n; i++)
		put16(e->data + 2 * i, v[i]);
}

static void add_long(uint16_t tag, uint32_t v)
{
	put32(add(tag, LONG, 1)->data, v);
}

static void add_bytes(uint16_t tag, uint16_t type, int n, const uint8_t *v)
{
	memcpy(add(tag, type, n)->data, v, n);
}

static void add_ascii(uint16_t tag, const char *s)
{
	add_bytes(tag, ASCII, strlen(s) + 1, (const uint8_t *)s);
}

static void add_rationals(uint16_t tag, uint16_t type, int n, const double *v)
{
	struct entry *e = add(tag, type, n);
	for (int i = 0; i < n; i++) {
		put32(e->data + 8 * i, (uint32_t)(int32_t)lround(v[i] * 10000));
		put32(e->data + 8 * i + 4, 10000);
	}
}

/* 3x3 inverse; 0 if singular. */
static int invert(const double m[9], double r[9])
{
	double d = m[0] * (m[4] * m[8] - m[5] * m[7]) -
		   m[1] * (m[3] * m[8] - m[5] * m[6]) +
		   m[2] * (m[3] * m[7] - m[4] * m[6]);
	if (fabs(d) < 1e-12)
		return 0;
	r[0] = (m[4] * m[8] - m[5] * m[7]) / d;
	r[1] = (m[2] * m[7] - m[1] * m[8]) / d;
	r[2] = (m[1] * m[5] - m[2] * m[4]) / d;
	r[3] = (m[5] * m[6] - m[3] * m[8]) / d;
	r[4] = (m[0] * m[8] - m[2] * m[6]) / d;
	r[5] = (m[2] * m[3] - m[0] * m[5]) / d;
	r[6] = (m[3] * m[7] - m[4] * m[6]) / d;
	r[7] = (m[1] * m[6] - m[0] * m[7]) / d;
	r[8] = (m[0] * m[4] - m[1] * m[3]) / d;
	return 1;
}

static void multiply(const double a[9], const double b[9], double r[9])
{
	for (int i = 0; i < 3; i++)
		for (int j = 0; j < 3; j++)
			r[3 * i + j] = a[3 * i] * b[j] + a[3 * i + 1] * b[3 + j] +
				       a[3 * i + 2] * b[6 + j];
}

int main(int argc, char **argv)
{
	if (argc != 22) {
		fprintf(stderr, "usage: see the comment at the top of pro1x-dng.c\n");
		return 2;
	}
	const char *in = argv[1], *out = argv[2];
	const int width = atoi(argv[3]), height = atoi(argv[4]);
	const int stride = atoi(argv[5]);
	const char *order = argv[6];
	const int black = atoi(argv[7]), white = atoi(argv[8]);
	const double gr = atof(argv[9]), gb = atof(argv[10]);
	double ccm[9];
	for (int i = 0; i < 9; i++)
		ccm[i] = atof(argv[11 + i]);
	const int orientation = atoi(argv[20]);
	const char *model = argv[21];

	if (width <= 0 || height <= 0 || stride < width * 5 / 4 || strlen(order) != 4 ||
	    gr <= 0 || gb <= 0) {
		fprintf(stderr, "bad size, stride, order or gains\n");
		return 2;
	}

	FILE *f = fopen(in, "rb");
	if (!f) {
		perror(in);
		return 1;
	}
	uint8_t *raw = malloc((size_t)stride * height);
	uint16_t *pix = malloc((size_t)width * height * 2);
	if (!raw || !pix || fread(raw, stride, height, f) != (size_t)height) {
		fprintf(stderr, "%s: short frame\n", in);
		return 1;
	}
	fclose(f);

	/* Unpack: four pixels' high bytes, then a byte of their low bits. */
	for (int y = 0; y < height; y++) {
		const uint8_t *s = raw + (size_t)y * stride;
		uint16_t *d = pix + (size_t)y * width;
		for (int x = 0; x + 3 < width; x += 4, s += 5)
			for (int k = 0; k < 4; k++)
				d[x + k] = (s[k] << 2) | ((s[4] >> (2 * k)) & 3);
	}

	/*
	 * The colour matrix: camera RGB to XYZ is sRGB-to-XYZ (D65) times the
	 * CCM times the white balance gains; DNG wants its inverse, scaled so
	 * that D65 white maps to a camera colour whose largest channel is 1.
	 */
	static const double srgb2xyz[9] = { 0.4124, 0.3576, 0.1805,
					    0.2126, 0.7152, 0.0722,
					    0.0193, 0.1192, 0.9505 };
	const double wb[9] = { gr, 0, 0, 0, 1, 0, 0, 0, gb };
	double t[9], cam2xyz[9], xyz2cam[9];
	multiply(srgb2xyz, ccm, t);
	multiply(t, wb, cam2xyz);
	if (!invert(cam2xyz, xyz2cam)) {
		fprintf(stderr, "singular colour matrix\n");
		return 2;
	}
	const double d65[3] = { 0.9505, 1.0, 1.089 };
	double maxc = 0;
	for (int i = 0; i < 3; i++) {
		double c = xyz2cam[3 * i] * d65[0] + xyz2cam[3 * i + 1] * d65[1] +
			   xyz2cam[3 * i + 2] * d65[2];
		maxc = fmax(maxc, c);
	}
	for (int i = 0; i < 9 && maxc > 0; i++)
		xyz2cam[i] /= maxc;
	const double neutral[3] = { 1.0 / gr, 1.0, 1.0 / gb };

	/* CFA pattern: 0 red, 1 green, 2 blue. */
	uint8_t cfa[4];
	for (int i = 0; i < 4; i++)
		cfa[i] = order[i] == 'R' ? 0 : order[i] == 'G' ? 1 : 2;

	const uint32_t pixels = (uint32_t)width * height * 2;

	/* The IFD entries, in tag order. */
	add_long(254, 0);				/* NewSubFileType */
	add_long(256, width);				/* ImageWidth */
	add_long(257, height);				/* ImageLength */
	add_short(258, 1, (uint16_t[]){ 16 });		/* BitsPerSample */
	add_short(259, 1, (uint16_t[]){ 1 });		/* Compression: none */
	add_short(262, 1, (uint16_t[]){ 32803 });	/* Photometric: CFA */
	add_ascii(271, "F(x)tec");			/* Make */
	add_ascii(272, model);				/* Model */
	struct entry *strip = add(273, LONG, 1);	/* StripOffsets, below */
	add_short(274, 1, (uint16_t[]){ (uint16_t)orientation });
	add_short(277, 1, (uint16_t[]){ 1 });		/* SamplesPerPixel */
	add_long(278, height);				/* RowsPerStrip */
	add_long(279, pixels);				/* StripByteCounts */
	add_short(284, 1, (uint16_t[]){ 1 });		/* PlanarConfiguration */
	add_ascii(305, "pro1x-camera");			/* Software */
	add_short(33421, 2, (uint16_t[]){ 2, 2 });	/* CFARepeatPatternDim */
	add_bytes(33422, BYTE, 4, cfa);			/* CFAPattern */
	add_bytes(50706, BYTE, 4, (uint8_t[]){ 1, 4, 0, 0 });	/* DNGVersion */
	add_bytes(50707, BYTE, 4, (uint8_t[]){ 1, 1, 0, 0 });	/* DNGBackwardVersion */
	{
		char unique[96];
		snprintf(unique, sizeof unique, "F(x)tec Pro1X %s", model);
		add_ascii(50708, unique);		/* UniqueCameraModel */
	}
	add_bytes(50710, BYTE, 3, (uint8_t[]){ 0, 1, 2 });	/* CFAPlaneColor */
	add_short(50711, 1, (uint16_t[]){ 1 });		/* CFALayout: rectangular */
	add_short(50714, 1, (uint16_t[]){ (uint16_t)black });	/* BlackLevel */
	add_short(50717, 1, (uint16_t[]){ (uint16_t)white });	/* WhiteLevel */
	add_rationals(50721, SRATIONAL, 9, xyz2cam);	/* ColorMatrix1 */
	add_rationals(50728, RATIONAL, 3, neutral);	/* AsShotNeutral */
	add_short(50778, 1, (uint16_t[]){ 21 });	/* CalibrationIlluminant1: D65 */

	/* Layout: header, IFD, the out-of-line values, the pixels. */
	const uint32_t ifd = 8, ifdSize = 2 + nentries * 12 + 4;
	uint32_t extra = ifd + ifdSize;
	for (int i = 0; i < nentries; i++)
		if (entries[i].size > 4)
			extra += (entries[i].size + 1) & ~1u;
	put32(strip->data, extra);

	f = fopen(out, "wb");
	if (!f) {
		perror(out);
		return 1;
	}
	uint8_t head[8] = { 'I', 'I', 42, 0 };
	put32(head + 4, ifd);
	fwrite(head, 1, 8, f);

	uint8_t buf[12];
	put16(buf, nentries);
	fwrite(buf, 1, 2, f);
	uint32_t at = ifd + ifdSize;
	for (int i = 0; i < nentries; i++) {
		struct entry *e = &entries[i];
		put16(buf, e->tag);
		put16(buf + 2, e->type);
		put32(buf + 4, e->count);
		if (e->size <= 4) {
			memset(buf + 8, 0, 4);
			memcpy(buf + 8, e->data, e->size);
		} else {
			put32(buf + 8, at);
			at += (e->size + 1) & ~1u;
		}
		fwrite(buf, 1, 12, f);
	}
	put32(buf, 0);				/* no next IFD */
	fwrite(buf, 1, 4, f);
	for (int i = 0; i < nentries; i++) {
		struct entry *e = &entries[i];
		if (e->size > 4) {
			fwrite(e->data, 1, e->size, f);
			if (e->size & 1)
				fputc(0, f);
		}
	}
	/* Little-endian 16-bit pixels, as the host is. */
	if (fwrite(pix, 2, (size_t)width * height, f) != (size_t)width * height ||
	    fclose(f)) {
		perror(out);
		return 1;
	}

	free(raw);
	free(pix);
	return 0;
}

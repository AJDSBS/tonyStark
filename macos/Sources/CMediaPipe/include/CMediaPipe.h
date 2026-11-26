#pragma once
#include <stdint.h>
#include <stddef.h>

typedef struct TSHandTracker TSHandTracker;
typedef struct { float x, y, z; } TSJoint;
#define TS_MAX_HANDS 2
#define TS_HANDEDNESS_UNKNOWN 0
#define TS_HANDEDNESS_LEFT 1
#define TS_HANDEDNESS_RIGHT 2
typedef struct {
    int has_image;
    int has_world;
    int handedness;
    TSJoint image[21];
    TSJoint world[21];
} TSHand;
typedef struct {
    unsigned int count;
    TSHand hands[TS_MAX_HANDS];
} TSHandResult;

#define TS_DELEGATE_CPU 1
#define TS_DELEGATE_GPU 2
TSHandTracker *ts_hand_create(const char *library, const char *model, int delegate, char *error, size_t capacity);
int ts_hand_detect(TSHandTracker *tracker, const uint8_t *bgra, int width, int height,
                   int stride, int64_t timestamp_ms, TSHandResult *result, char *error, size_t capacity);
void ts_hand_close(TSHandTracker *tracker);

typedef struct TSFaceTracker TSFaceTracker;
#define TS_FACE_LANDMARKS 478
typedef struct {
    unsigned int count;
    unsigned int landmark_count;
    TSJoint landmarks[TS_FACE_LANDMARKS];
    int has_transform;
    float transform[16];
} TSFaceResult;
TSFaceTracker *ts_face_create(const char *library, const char *model, int delegate, char *error, size_t capacity);
int ts_face_detect(TSFaceTracker *tracker, const uint8_t *bgra, int width, int height,
                   int stride, int64_t timestamp_ms, TSFaceResult *result, char *error, size_t capacity);
void ts_face_close(TSFaceTracker *tracker);

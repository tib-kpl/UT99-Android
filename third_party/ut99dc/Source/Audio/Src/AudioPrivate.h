/*=============================================================================
	AudioPrivate.h: Unreal audio private header file.
	Copyright 1999 Epic Games, Inc. All Rights Reserved.
=============================================================================*/

/*----------------------------------------------------------------------------
	Audio public includes.
----------------------------------------------------------------------------*/

#include "Audio.h"

/*-----------------------------------------------------------------------------
	Audio private includes.
-----------------------------------------------------------------------------*/

/*-----------------------------------------------------------------------------
	The End.
-----------------------------------------------------------------------------*/


// UT99_ANDROID_AUDIO_TRACE: audio lifecycle events in logcat (tag UT99Audio).
#if defined(__ANDROID__)
extern "C" int __android_log_print( int Prio, const char* Tag, const char* Fmt, ... );
#define AULOG(...) __android_log_print( 4 /* ANDROID_LOG_INFO */, "UT99Audio", __VA_ARGS__ )
#else
#define AULOG(...) ((void)0)
#endif

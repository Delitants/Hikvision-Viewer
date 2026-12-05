# Hikvision Viewer

![Hikvision Viewer icon](Assets/AppIcon.png)

An independent, native Apple Silicon Mac app for viewing Hikvision recorder cameras and playing recordings. It connects directly over your LAN or VPN.

## Install

1. Install [VLC for Mac](https://www.videolan.org/vlc/) in `/Applications/VLC.app` for video playback.
2. Download the Mac app from [Releases](https://github.com/Delitants/Hikvision-Viewer/releases), unzip it, and move **Hikvision Viewer.app** to Applications.
3. Open the app. It imports recorder addresses, channels, and saved camera names from an existing iVMS-4200 installation when available. Enter each recorder's username and password when prompted. Passwords are stored in macOS Keychain.

After an update, macOS may ask for permission to read a saved recorder password from Keychain.

This preview is not Apple notarized. If macOS blocks its first launch, follow [Apple's Open Anyway instructions](https://support.apple.com/en-us/102445) after checking that you downloaded it from this repository.

Click a recorder’s chevron to expand or collapse its cameras. Choose a camera for live view. Single and **Four cameras** both start with the lower-bandwidth substream and **Low delay** buffering. Use **Main** for full-quality live video, or **Smooth** to buffer more video. If a substream fails to open, the app tries main; slow starts and stalls reconnect on the substream. The status line changes from Connecting to Live when video appears and reports buffering if the picture stalls. For playback, choose a camera, open **Recordings**, select one day or a range of up to seven days in the calendar, and click **Search**. The timeline shows available footage. Click a time to play, drag to move through the recording, or use the zoom buttons and mouse wheel.

To save footage, click **Download…** after searching for recordings, choose the **From** and **To** times, then click **Save MP4…**. The file uses H.264 video and AAC audio when present, so it can play in QuickTime and other MP4 players. Downloads skip gaps with no recording.

Use **Devices** to add an NVR or camera by address or edit its channels. **Search LAN** finds ONVIF and Hikvision SADP devices. Choose **Activate…** to set an inactive camera’s administrator password in the viewer. Choose **Configure…** to set DHCP or a static IPv4 address on a supported Hikvision device. Once the camera has a reachable address, choose **Add…**.

After connecting, **Camera Names** reads channel names from a compatible device. Playback reconnects after interruptions and can switch to a lower-bandwidth recorded substream when the recorder provides one.

If the timeline differs from the camera's date and time overlay, open that device's **Settings** and choose **Recorder local clock** with its time zone.

The app uses RTSP for video and Hikvision ISAPI for recording search. It does not include Hik-Connect cloud access or the other iVMS modules. It leaves iVMS-4200 unchanged.

Hikvision Viewer is an independent project and is not affiliated with Hikvision.

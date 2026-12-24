# handy

## HandySync website

Open Profile → Connect HandySync website. Sign in with the HandySync password
for the same roll number at https://handysync.vercel.app. The two Firebase
sessions are separate; the website never receives the college password.

The first link uses existing website attendance and timetable if available,
otherwise it seeds them from the app. Phone tasks and self-marked attendance
are copied once. While linked, task and mark edits use the shared workspace.
Home → Sync now fetches college totals and publishes them. If a subject
disappears, review the semester change on the website before replacing it.
Disconnecting or signing out returns to the original Handy records without
deleting the website workspace. Coding profiles, notification preferences
and leave requests remain separate.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Lab: Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Cookbook: Useful Flutter samples](https://docs.flutter.dev/cookbook)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

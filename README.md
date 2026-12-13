# PaAyo mobile

STI campus equipment maintenance & reporting app (Flutter).

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

Mobile Running: 
- Full copy of the run steps: see **MOBILE_RUNNING.md**
- on the phone open the developer options (wireless debugging)
- ipconfig to check to IPv4 address & copy the port
- & "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe" connect 192.168.1.21:42333 (use the phone ip:port from developer options — works on any Windows user/laptop; old classmate path was `C:\Users\jc suan\...`)
- flutter devices to confirm if the ip address exist
- flutter run then click or choose the phone ip address
- r to hot reload
- R to hot restart
- q to exit development


Web Running:
- php artisan serve to run the web server (localhost:8000 for accessing MFA office 365)
- php artisan reverb:start to make it live viewing (no refresh needed for some parts)
- php artisan serve --host=0.0.0.0 --port=8000 (to connect to mobile)


Web to Email form for registering as reporter:
- php artisan serve --host=0.0.0.0 --port=8000

should we remove this? or like theres a mode that when on or turn on or click to guide mode the system will shows how to report like on the image 3 or like on the modern mobile apps right now that theres a tutorial mode or like on games that theres a bubble text that will pop point to that area or field then you click any empty area it will next to the next step guide like that until you reach the end of the tutorial or guide mode


no duplication of gmail in the equipment reporters list

Enter your employee ID and 6-digit PIN so nobody else can report under your name.\
We'll email a link

Your PIN is emailed to you when the maintenance office adds or approves you as a reporter. 
No PIN or no email on file?

---

## Extra notes (this PC / current LAN)

Repo: https://github.com/Kairvls/PaAyo_mobile.git

API host is centralized in `lib/core/constants/api.dart` (`Api.host`).  
Current LAN IPv4 for this machine: `192.168.1.24` — update that constant when `ipconfig` changes.

ADB on this PC (when not using the path above):

`C:\Users\aljon\AppData\Local\Android\Sdk\platform-tools\adb.exe`

```powershell
$adb = "C:\Users\aljon\AppData\Local\Android\Sdk\platform-tools\adb.exe"
& $adb pair 192.168.1.21:PAIR_PORT
& $adb connect 192.168.1.21:CONNECT_PORT   # use a colon, not a dot
& $adb devices
```

Backend for phone access (must bind all interfaces):

```powershell
cd C:\xampp\htdocs\STI-PRISM
php artisan serve --host=0.0.0.0 --port=8000
```

Confirm API from this PC: `http://192.168.1.24:8000/api/rooms`

Helper script: `tool/adb-connect.ps1`


in the mobile/web about borrowing since its 5 hrs before it can be return whats the correct logic for that instead? im not sure about 5 hours or should we have a maintenance for that (and does this affect anything?) 

our panel wants to have a one homepage only for reporting and borrowing then 1 pin gate and then inside can have a choice whether to borrow or report

i have a plan in our borrowing mobile that we can apply the bulk scanning like for example the borrower scan the 50 bulk chair equipment then via scanning that we can increment or decrement the item like if 5 below so the tracking is individual since also not just one item is want to borrow like all you borrow if below 5 then  so if bulk tracking how do we track those bulk since they still have individual details right? and if release the system admin may scan those 

in the borrowing side of our system, when scanning a qr code of an item in the mobile for the borrowing, it should pick the other items of the same kind in the room, making it a set and the user may edit the quantity after. the id's of each item should be automatically fetched for preview. after the submission, when releasing of those items starts, the system administrator will have to manually scan each qr code for the individual item ids/qr in the maintenance part of the mobile and will return those ids to the request untill the number of quantity in the requests will be filled. it is also a possibilty  that the requests quantity may not be filled, which is okay too. now when return the bulk, the returning should also be in scanning of the qr code, each items can also be marked with the statuses good, damaged while after each scan. the missing status willl be revealed when the scanning is finished but those items have not been scanned yet.
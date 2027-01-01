// speedrun-iphone: a real iPhone's side of the computer for speedrun (host/iphone.odin starts it).
// Simulators have `simctl`; a phone on USB has Apple's own services, which go-ios speaks from Linux
// and macOS alike. So no Mac is needed while flows run: one made the helper's file, once
// (agent/ios/build-iphone.sh).
//
//	speedrun-iphone list                        the iPhones on USB, one a line: id, name, iOS, model
//	speedrun-iphone serve --udid <id> --helper <file> [--log <file>]
//	speedrun-iphone remove --udid <id> (--helper <file> | --bundle <app id>)
//
// serve opens the phone's developer tunnel, installs the helper when the phone does not have this
// one, starts it, and prints one line of JSON: the local port that reaches the helper, and the one
// it takes commands on (control.go). It ends, and stops the helper, when its stdin closes: the run
// that started it is over, however it ended. The run's token comes in SPEEDRUN_TOKEN, never on the
// command line, which every user of the machine can read.
package main

import (
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/signal"
	"syscall"

	"github.com/danielpaulus/go-ios/ios"
	"github.com/danielpaulus/go-ios/ios/golog"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	flags := flag.NewFlagSet(os.Args[1], flag.ExitOnError)
	udid := flags.String("udid", "", "the iPhone's id")
	helper := flags.String("helper", "", "the helper's file, made by agent/ios/build-iphone.sh")
	bundle := flags.String("bundle", "", "the helper's app id on the phone")
	logPath := flags.String("log", "", "where the helper's and this program's log goes")
	_ = flags.Parse(os.Args[2:])

	var out io.Writer = io.Discard
	if *logPath != "" {
		f, err := os.OpenFile(*logPath, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
		if err != nil {
			fail(err)
		}
		defer f.Close()
		out = f
	}
	golog.SetLogger(slog.New(slog.NewTextHandler(out, &slog.HandlerOptions{Level: slog.LevelInfo})))

	switch os.Args[1] {
	case "list":
		if err := list(os.Stdout); err != nil {
			fail(err)
		}
	case "remove":
		if err := remove(*udid, *helper, *bundle); err != nil {
			fail(err)
		}
	case "serve":
		// Ctrl-C reaches every process of the terminal: this one goes on until the run has put the
		// phone in order and closes its stdin.
		signal.Ignore(syscall.SIGINT, syscall.SIGHUP)
		if err := serve(*udid, *helper, os.Getenv("SPEEDRUN_TOKEN"), out); err != nil {
			answer(map[string]any{"error": err.Error()})
			os.Exit(1)
		}
	default:
		usage()
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: speedrun-iphone list | serve --udid <id> --helper <file> [--log <file>] | remove --udid <id> (--helper <file> | --bundle <app id>)")
	os.Exit(2)
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, err)
	os.Exit(1)
}

func answer(v any) {
	b, _ := json.Marshal(v)
	fmt.Println(string(b))
}

// list prints the iPhones on USB. One known only over Wi-Fi is left out: a tunnel needs USB.
func list(w io.Writer) error {
	devices, err := ios.ListDevices()
	if err != nil {
		return fmt.Errorf("cannot ask for iPhones on USB (is usbmuxd running?): %w", err)
	}
	for _, d := range devices.DeviceList {
		if d.Properties.ConnectionType == "Network" {
			continue
		}
		name, version, model := "iPhone", "", ""
		if v, err := ios.GetValues(d); err == nil {
			name, version, model = v.Value.DeviceName, v.Value.ProductVersion, v.Value.ProductType
		}
		fmt.Fprintf(w, "%s\t%s\t%s\t%s\n", d.Properties.SerialNumber, name, version, model)
	}
	return nil
}

func remove(udid, helper, bundle string) error {
	if bundle == "" {
		h, err := readHelper(helper)
		if err != nil {
			return err
		}
		bundle = h.bundle
	}
	if udid == "" {
		return errors.New("name the iPhone with --udid")
	}
	device, err := ios.GetDevice(udid)
	if err != nil {
		return fmt.Errorf("iPhone %s is not on USB: %w", udid, err)
	}
	return uninstall(device, bundle)
}

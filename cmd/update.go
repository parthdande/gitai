package main

import (
	"bytes"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
)

// doUpdate downloads install.sh and runs it with GITAI_UPDATE=true.
// The script fetches the latest prebuilt binary from GitHub Releases
// and swaps it into place — no Go, no source clone. ~/.gitai/ (config,
// prompts) lives outside the binary and is preserved.
//
// The script is piped into `sh -` rather than saved to a temp file so
// nothing is left on disk.
func doUpdate() {
	if _, err := exec.LookPath("curl"); err != nil {
		fmt.Println("Error: curl is not installed. Please install curl (https://curl.se).")
		os.Exit(1)
	}

	fmt.Println("Updating GitAI...")
	scriptURL := "https://raw.githubusercontent.com/parthdande/gitai/main/install.sh"

	resp, err := http.Get(scriptURL)
	if err != nil {
		fmt.Printf("Failed to download install script: %v\n", err)
		os.Exit(1)
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		fmt.Printf("Failed to download install script (status: %d)\n", resp.StatusCode)
		os.Exit(1)
	}

	script, err := io.ReadAll(resp.Body)
	if err != nil {
		fmt.Printf("Failed to read install script: %v\n", err)
		os.Exit(1)
	}

	cmd := exec.Command("sh", "-")
	cmd.Env = append(os.Environ(), "GITAI_UPDATE=true")
	cmd.Stdin = bytes.NewReader(script)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr

	if err := cmd.Run(); err != nil {
		fmt.Println("\nUpdate failed. Run manually: curl -sL " + scriptURL + " | sh")
		os.Exit(1)
	}
	fmt.Println("\nUpdate complete!")
}

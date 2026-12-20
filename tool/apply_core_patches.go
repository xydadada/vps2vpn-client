// Applies reviewed fixes to the pinned Core dependency.
package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

type patchSpec struct {
	revision string
	diff     string
	before   string
	after    string
}

var fallbackPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "25a7998cdfd7296149b903090b6b8a6371d51687",
	before:   "d6f61348844ca88c64bd017a8bb8255dfadfe8a6",
	after:    "5472c92ffe8ab5289c304060d73f03d7f6869c0c",
}

var urlTestEventsPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "28b80b10ddc96826723f0a1e4df1793336fbd829",
	before:   "9cd4fa01a3407645de29315b8eecb04891c179ee",
	after:    "d7bf5893aff4df86dde29a9c1a55c2013e6c728f",
}

var urlTestNetworkPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "3cf125026fc3d01c507b29dd8c3feddf142009b2",
	before:   "791d10f37f613ace1cadf0467240e04e487c0231",
	after:    "61c193b8579aea614094db0f90b7a058bf1f1894",
}

var androidSystemDNSPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "f0a7e03227e1ce5bf40d040914a9f359df8c9034",
	before:   "138e95d57bfda8d853d9b817f3c43e56dd5e08f4",
	after:    "a44194127bff8df67a7240dd6130d0e62391db3b",
}

var controllerPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "7e5d6c980ab7f5e514fde3e43ba4be8e46346442",
	before:   "b1659cd085d278193a94ed860e3bfd9a8721d95e",
	after:    "edae0d6beff38ebf3df994da317a4fac7d6944c1",
}

var websocketPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "75dea9aeabf4d1ac2998046789adab9d506b27d5",
	before:   "0e4d38ec9313c525570fb18c6f1ffef3d265507c",
	after:    "8139fbe3acf62425839126b71c33ce81b58013de",
}

var expectedStatusPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "539375a740fa9ad9ad7a4bc6a5ae9a3b74ad3f1b",
	before:   "f268ee16537b8929baec6d05807daba0281dc19b",
	after:    "b8c5fbf5b7f9451d743e85c4290de36c77af4219",
}

var tuicColdDialPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "ca1a0045defe08adabe70a0ef399059003a79200",
	before:   "402dba652156411e9ea13d3ea366644a32291788",
	after:    "bcd27ac730a23cc8b974b270b824baf3e645c8d4",
}

var tuicRetirementPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "e632ce406f017b55bded7e57eec8c39adc74984a",
	before:   "6a090e460d8cc547341938cb15e6f2b2610e9c80",
	after:    "19d492ca510dd92288813172dd3791d62707cf6d",
}

var groupDialFailuresPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "2cfe6d56d83611c56b7d6d05b526ff749e0f9ed7",
	before:   "27900604d1eb056054bafad9a3fb0d58d35bf3aa",
	after:    "fc08eb90ef7c1f8ef2f71be403deb78d736362f8",
}

var networkHealthPatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "737e8689b7eb0e2b786f1fe37a5646602fb31f9a",
	before:   "c8729ed0cfd46c8413197fc11bf72ef541356853",
	after:    "53945f633087fac705dfcca6dddd7c78685f19ea",
}

var queueRacePatch = patchSpec{
	revision: "5b453f80dbcee6b3ecfb0415bcace24a48c88707",
	diff:     "ec943f15cd47c1f0f74557d59fdf3407a8b0fb4c",
	before:   "c328420407846b389ac3970353b013a655a0405e",
	after:    "748f5ad35481f13d1ee1d3905aea6083938fdf11",
}

const coreSubmodule = "core/Clash.Meta"
const androidSystemDNSSource = "dns/patch_android.go"
const androidSystemDNSDiff = "tool/patches/clash-meta-android-system-dns.patch"
const controllerSource = "hub/route/server.go"
const controllerDiff = "tool/patches/clash-meta-controller-lifecycle.patch"
const fallbackSource = "adapter/outboundgroup/fallback.go"
const fallbackDiff = "tool/patches/clash-meta-fallback-concurrency.patch"
const urlTestEventsSource = "adapter/adapter.go"
const urlTestEventsDiff = "tool/patches/clash-meta-urltest-events.patch"
const urlTestNetworkSource = "adapter/outboundgroup/urltest.go"
const urlTestNetworkDiff = "tool/patches/clash-meta-urltest-network-cache.patch"
const websocketSource = "transport/vmess/websocket.go"
const websocketDiff = "tool/patches/clash-meta-websocket-control-bounds.patch"
const expectedStatusSource = "adapter/provider/patch.go"
const expectedStatusDiff = "tool/patches/clash-meta-provider-expected-status.patch"
const tuicColdDialSource = "transport/tuic/v5/client.go"
const tuicColdDialDiff = "tool/patches/clash-meta-tuic-cold-dial-cancel.patch"
const tuicRetirementSource = "adapter/outbound/tuic.go"
const tuicRetirementDiff = "tool/patches/clash-meta-tuic-pool-retirement.patch"
const groupDialFailuresSource = "adapter/outboundgroup/groupbase.go"
const groupDialFailuresDiff = "tool/patches/clash-meta-group-dial-failures.patch"
const networkHealthSource = "adapter/provider/healthcheck.go"
const networkHealthDiff = "tool/patches/clash-meta-network-health.patch"
const queueRaceSource = "common/queue/queue.go"
const queueRaceDiff = "tool/patches/clash-meta-queue-race.patch"

func gitOutput(directory string, args ...string) (string, error) {
	command := exec.Command("git", args...)
	command.Dir = directory
	output, err := command.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("git %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(string(output)))
	}
	return strings.TrimSpace(string(output)), nil
}

func applyControllerPatch(root string, expected patchSpec) error {
	return applyVerifiedCorePatch(root, expected, controllerSource, controllerDiff)
}

func applyVerifiedCorePatch(root string, expected patchSpec, sourcePath, diffPath string) error {
	link, err := gitOutput(root, "rev-parse", "HEAD:"+coreSubmodule)
	if err != nil {
		return err
	}
	if link != expected.revision {
		return fmt.Errorf("Core gitlink %s is not the reviewed revision %s", link, expected.revision)
	}
	core := filepath.Join(root, filepath.FromSlash(coreSubmodule))
	revision, err := gitOutput(core, "rev-parse", "HEAD")
	if err != nil {
		return err
	}
	if revision != expected.revision {
		return fmt.Errorf("Core checkout %s does not match the gitlink %s", revision, expected.revision)
	}
	patch := filepath.Join(root, filepath.FromSlash(diffPath))
	patchHash, err := gitOutput(root, "hash-object", "--path="+diffPath, diffPath)
	if err != nil {
		return err
	}
	if patchHash != expected.diff {
		return fmt.Errorf("Core controller patch %s is not the reviewed patch %s; refusing to apply it", patchHash, expected.diff)
	}
	gitDir, err := gitOutput(core, "rev-parse", "--absolute-git-dir")
	if err != nil {
		return err
	}
	lock := filepath.Join(gitDir, "vps2vpn-controller-patch.lock")
	deadline := time.Now().Add(30 * time.Second)
	for {
		err = os.Mkdir(lock, 0700)
		if err == nil {
			break
		}
		if !os.IsExist(err) || time.Now().After(deadline) {
			return fmt.Errorf("cannot acquire Core patch lock %s: %w", lock, err)
		}
		time.Sleep(50 * time.Millisecond)
	}
	defer os.Remove(lock)

	hash, err := gitOutput(core, "hash-object", "--path="+sourcePath, sourcePath)
	if err != nil {
		return err
	}
	if hash == expected.after {
		fmt.Println("Core controller patch already verified")
		return nil
	}
	if hash != expected.before {
		return fmt.Errorf("Core controller source %s matches neither reviewed input nor output; refusing to overwrite it", hash)
	}
	if _, err = gitOutput(core, "apply", "--check", "--ignore-space-change", patch); err != nil {
		return err
	}
	if _, err = gitOutput(core, "apply", "--ignore-space-change", patch); err != nil {
		return err
	}
	hash, err = gitOutput(core, "hash-object", "--path="+sourcePath, sourcePath)
	if err != nil {
		return err
	}
	if hash != expected.after {
		return fmt.Errorf("Core controller patch produced unexpected source %s; build stopped", hash)
	}
	fmt.Println("Core controller patch applied and verified")
	return nil
}

func main() {
	root, err := gitOutput("", "rev-parse", "--show-toplevel")
	if err == nil {
		err = applyControllerPatch(root, controllerPatch)
		if err == nil {
			err = applyVerifiedCorePatch(root, androidSystemDNSPatch, androidSystemDNSSource, androidSystemDNSDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, fallbackPatch, fallbackSource, fallbackDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, urlTestEventsPatch, urlTestEventsSource, urlTestEventsDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, urlTestNetworkPatch, urlTestNetworkSource, urlTestNetworkDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, websocketPatch, websocketSource, websocketDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, expectedStatusPatch, expectedStatusSource, expectedStatusDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, tuicColdDialPatch, tuicColdDialSource, tuicColdDialDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, tuicRetirementPatch, tuicRetirementSource, tuicRetirementDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, groupDialFailuresPatch, groupDialFailuresSource, groupDialFailuresDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, networkHealthPatch, networkHealthSource, networkHealthDiff)
		}
		if err == nil {
			err = applyVerifiedCorePatch(root, queueRacePatch, queueRaceSource, queueRaceDiff)
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

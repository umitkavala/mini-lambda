//go:build e2e

package e2e

import (
	"archive/zip"
	"bytes"
	"crypto/rand"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
)

// TestFunctionsWithBoto3 runs functions_boto3.py, which holds the full contract
// of the functions API. The CLI tests below repeat the main cases.
func TestFunctionsWithBoto3(t *testing.T) {
	python := os.Getenv("MINILAMBDA_PYTHON")
	if python == "" {
		t.Fatal("MINILAMBDA_PYTHON is not set; run make e2e")
	}
	s := startWithFunctions(t, t.TempDir())

	cmd := exec.Command(python, "functions_boto3.py")
	cmd.Env = append(dummyAWS(t), "MINILAMBDA_URL="+s.url)
	out, err := cmd.CombinedOutput()
	t.Logf("%s", out)
	if err != nil {
		t.Errorf("boto3 tests: %v", err)
	}
}

func TestFunctionLifecycleWithCLI(t *testing.T) {
	s := startWithFunctions(t, t.TempDir())
	name := newName(t, s)

	created := createWithCLI(t, s, name)
	if created.FunctionName != name || created.Timeout != 3 || created.CodeSha256 == "" {
		t.Errorf("create-function returned %+v", created)
	}

	partialARN := strings.Join(strings.Split(created.FunctionArn, ":")[4:], ":")
	for _, id := range []string{name, partialARN, created.FunctionArn} {
		if got := getWithCLI(t, s, id); got.Configuration != created {
			t.Errorf("get-function %s returned %+v, want %+v", id, got.Configuration, created)
		}
	}

	mustAWS(t, s, "delete-function", "--function-name", name)
	wantCLIError(t, s, "ResourceNotFoundException", "get-function", "--function-name", name)
	createWithCLI(t, s, name)
}

func TestCreateDuplicateWithCLI(t *testing.T) {
	s := startWithFunctions(t, t.TempDir())
	name := newName(t, s)
	created := createWithCLI(t, s, name)

	wantCLIError(t, s, "ResourceConflictException", createArgs(t, name)...)

	if got := getWithCLI(t, s, name); got.Configuration != created {
		t.Errorf("function is now %+v, want it unchanged: %+v", got.Configuration, created)
	}
}

func TestUnknownFunctionWithCLI(t *testing.T) {
	s := startWithFunctions(t, t.TempDir())
	name := newName(t, s)

	wantCLIError(t, s, "ResourceNotFoundException", "get-function", "--function-name", name)
	wantCLIError(t, s, "ResourceNotFoundException", "delete-function", "--function-name", name)
}

func TestListFunctionsWithCLI(t *testing.T) {
	s := startWithFunctions(t, t.TempDir())
	var want []string
	for range 3 {
		name := newName(t, s)
		createWithCLI(t, s, name)
		want = append(want, name)
	}

	// The CLI follows the markers by itself. Small pages make it need them.
	var got []string
	out := mustAWS(t, s, "list-functions", "--page-size", "2", "--query", "Functions[].FunctionName")
	decodeJSON(t, out, &got)

	slices.Sort(got)
	if unique := slices.Compact(slices.Clone(got)); len(unique) != len(got) {
		t.Errorf("list-functions repeats a function: %v", got)
	}
	for _, name := range want {
		if !slices.Contains(got, name) {
			t.Errorf("list-functions = %v, %s is missing", got, name)
		}
	}
}

// Needs a process of its own, so it does not run against a deployed service.
func TestFunctionsSurviveRestart(t *testing.T) {
	data := t.TempDir()
	s := startWithFunctions(t, data)
	name := newName(t, s)
	created := createWithCLI(t, s, name)
	code := download(t, getWithCLI(t, s, name).Code.Location)

	if err := s.cmd.Process.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	if exit := s.waitExit(t); exit != 0 {
		t.Fatalf("exit code = %d, want 0\noutput:\n%s", exit, s.output.String())
	}
	s = startWithFunctions(t, data)

	got := getWithCLI(t, s, name)
	if got.Configuration != created {
		t.Errorf("after a restart: %+v, want %+v", got.Configuration, created)
	}
	if !bytes.Equal(download(t, got.Code.Location), code) {
		t.Error("the code changed during a restart")
	}
}

// configuration holds the settings that never change after a create.
type configuration struct {
	FunctionName string
	FunctionArn  string
	Runtime      string
	Role         string
	Handler      string
	Timeout      int
	MemorySize   int
	CodeSize     int64
	CodeSha256   string
	LastModified string
}

type function struct {
	Configuration configuration
	Code          struct{ Location string }
}

func startWithFunctions(t *testing.T, data string) *service {
	t.Helper()
	t.Setenv("MINILAMBDA_DATA_DIR", data)
	return startReady(t)
}

// dummyAWS is a complete environment: no profile or credentials of the person
// or pipeline that runs the tests can leak in.
func dummyAWS(t *testing.T) []string {
	t.Helper()
	return []string{
		"PATH=" + os.Getenv("PATH"),
		"HOME=" + t.TempDir(),
		"AWS_ACCESS_KEY_ID=test",
		"AWS_SECRET_ACCESS_KEY=test",
		"AWS_REGION=eu-north-1",
		"AWS_EC2_METADATA_DISABLED=true",
		"AWS_MAX_ATTEMPTS=1", // A retry would hide a failure.
		"AWS_PAGER=",
	}
}

func runAWS(t *testing.T, s *service, args ...string) (stdout, stderr string, err error) {
	t.Helper()
	cmd := exec.Command("aws", append([]string{"lambda", "--endpoint-url", s.url, "--output", "json"}, args...)...)
	var out, errOut bytes.Buffer
	cmd.Env, cmd.Stdout, cmd.Stderr = dummyAWS(t), &out, &errOut
	err = cmd.Run()
	return out.String(), errOut.String(), err
}

func mustAWS(t *testing.T, s *service, args ...string) string {
	t.Helper()
	stdout, stderr, err := runAWS(t, s, args...)
	if err != nil {
		t.Fatalf("aws lambda %s: %v\n%s", args[0], err, stderr)
	}
	return stdout
}

func wantCLIError(t *testing.T, s *service, code string, args ...string) {
	t.Helper()
	_, stderr, err := runAWS(t, s, args...)
	if err == nil {
		t.Errorf("aws lambda %s succeeded, want %s", args[0], code)
	} else if !strings.Contains(stderr, "("+code+")") {
		t.Errorf("aws lambda %s: want %s, got: %s", args[0], code, stderr)
	}
}

func newName(t *testing.T, s *service) string {
	t.Helper()
	name := "e2e-" + rand.Text()
	t.Cleanup(func() {
		// Not found is fine: some tests delete the function themselves.
		_, stderr, err := runAWS(t, s, "delete-function", "--function-name", name)
		if err != nil && s.cmd == nil && !strings.Contains(stderr, "(ResourceNotFoundException)") {
			t.Errorf("clean up %s: %s", name, stderr)
		}
	})
	return name
}

func createArgs(t *testing.T, name string) []string {
	t.Helper()
	return []string{
		"create-function", "--function-name", name, "--runtime", "python3.14",
		"--role", "arn:aws:iam::000000000000:role/e2e", "--handler", "app.handler",
		"--zip-file", "fileb://" + writeZip(t),
	}
}

func createWithCLI(t *testing.T, s *service, name string) configuration {
	t.Helper()
	var c configuration
	decodeJSON(t, mustAWS(t, s, createArgs(t, name)...), &c)
	return c
}

func getWithCLI(t *testing.T, s *service, id string) function {
	t.Helper()
	var f function
	decodeJSON(t, mustAWS(t, s, "get-function", "--function-name", id), &f)
	return f
}

func writeZip(t *testing.T) string {
	t.Helper()
	var buf bytes.Buffer
	w := zip.NewWriter(&buf)
	f, err := w.Create("app.py")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.WriteString(f, "def handler(event, context):\n    return event\n"); err != nil {
		t.Fatal(err)
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(t.TempDir(), "code.zip")
	if err := os.WriteFile(name, buf.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	return name
}

func download(t *testing.T, url string) []byte {
	t.Helper()
	resp, err := client.Get(url)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("download: status = %d, want 200", resp.StatusCode)
	}
	return body
}

func decodeJSON(t *testing.T, text string, into any) {
	t.Helper()
	if err := json.Unmarshal([]byte(text), into); err != nil {
		t.Fatalf("decode %q: %v", text, err)
	}
}

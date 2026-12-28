//go:build infra

package infra

import (
	"encoding/base64"
	"maps"
	"os"
	"regexp"
	"slices"
	"strings"
	"testing"
)

var environments = []string{"acc", "prod"}

// The only resource types we may create. The AWS account is shared, so types
// that change account-wide settings, users or default resources stay out. So do
// inbound rules, SSH keys and managed policy attachments.
var allowedTypes = []string{
	"aws_cloudwatch_log_group",
	"aws_default_security_group", // The one inside our own VPC.
	"aws_ebs_volume",
	"aws_ecr_lifecycle_policy",
	"aws_ecr_repository",
	"aws_iam_instance_profile",
	"aws_iam_openid_connect_provider",
	"aws_iam_role",
	"aws_iam_role_policy",
	"aws_instance",
	"aws_internet_gateway",
	"aws_route_table",
	"aws_route_table_association",
	"aws_s3_bucket",
	"aws_s3_bucket_public_access_block",
	"aws_s3_bucket_versioning",
	"aws_scheduler_schedule",
	"aws_security_group",
	"aws_ssm_document",
	"aws_subnet",
	"aws_volume_attachment",
	"aws_vpc",
	"aws_vpc_security_group_egress_rule",
}

// The attribute holding the name we choose, for types that share a namespace
// with the rest of the account.
var nameAttribute = map[string]string{
	"aws_cloudwatch_log_group": "name",
	"aws_ecr_repository":       "name",
	"aws_iam_instance_profile": "name",
	"aws_iam_role":             "name",
	"aws_s3_bucket":            "bucket",
	"aws_scheduler_schedule":   "name",
	"aws_security_group":       "name",
	"aws_ssm_document":         "name",
}

func TestOnlyReviewedResourceTypes(t *testing.T) {
	eachStack(t, stacks, func(t *testing.T, _ string, s stack) {
		for _, r := range s.resources {
			if r.Mode != "managed" {
				// A lookup could find the other project's resources.
				t.Errorf("%s: data sources are not allowed", r.Address)
			} else if !slices.Contains(allowedTypes, r.Type) {
				t.Errorf("%s: resource type was not reviewed", r.Address)
			}
		}
	})
}

func TestEveryResourceIsNamedAsOurs(t *testing.T) {
	eachStack(t, stacks, func(t *testing.T, _ string, s stack) {
		for _, r := range s.resources {
			key, ok := nameAttribute[r.Type]
			if name := strings.TrimPrefix(r.str(key), "/"); ok && !strings.HasPrefix(name, "mini-lambda") {
				t.Errorf("%s: %s = %q, want the mini-lambda prefix", r.Address, key, name)
			}
		}
	})
}

func TestEveryResourceIsTaggedAsOurs(t *testing.T) {
	eachStack(t, stacks, func(t *testing.T, name string, s stack) {
		for _, r := range s.resources {
			if s.taggable[r.Type] {
				checkTags(t, r, name)
			}
			if r.Type == "aws_instance" {
				checkTags(t, r.block("root_block_device"), name)
			}
		}
	})
}

func checkTags(t *testing.T, r resource, env string) {
	t.Helper()
	tags, _ := r.Values["tags"].(map[string]any) // No tags gives an empty map.
	// The $20 budget filters on project, which other work shares. app is only ours.
	expected := map[string]string{"project": "lambda-learning", "app": "mini-lambda", "environment": env}
	for key, want := range expected {
		if tags[key] != want {
			t.Errorf("%s: tag %s = %v, want %s", r.Address, key, tags[key], want)
		}
	}
}

func TestNoInboundTrafficAndHTTPSOnlyOutbound(t *testing.T) {
	eachStack(t, environments, func(t *testing.T, _ string, s stack) {
		wantNoRules(t, s.one(t, "aws_security_group"), "ingress")
		wantNoRules(t, s.one(t, "aws_default_security_group"), "ingress")
		wantNoRules(t, s.one(t, "aws_default_security_group"), "egress")
		s.one(t, "aws_vpc_security_group_egress_rule").want(t, map[string]any{
			"ip_protocol": "tcp", "from_port": 443.0, "to_port": 443.0,
		})
	})
}

func wantNoRules(t *testing.T, r resource, direction string) {
	t.Helper()
	if rules, _ := r.Values[direction].([]any); len(rules) != 0 {
		t.Errorf("%s has %s rules: %v", r.Address, direction, rules)
	}
}

func TestInstance(t *testing.T) {
	eachStack(t, environments, func(t *testing.T, _ string, s stack) {
		server := s.one(t, "aws_instance")
		server.want(t, map[string]any{"instance_type": "t4g.micro"})
		server.block("metadata_options").want(t, map[string]any{
			"http_tokens": "required", "http_put_response_hop_limit": 1.0,
		})
		// The default, unlimited, can add to the bill.
		server.block("credit_specification").want(t, map[string]any{"cpu_credits": "standard"})

		root, data := server.block("root_block_device"), s.one(t, "aws_ebs_volume")
		root.want(t, map[string]any{"encrypted": true, "volume_type": "gp3"})
		data.want(t, map[string]any{"encrypted": true, "type": "gp3"})
		rootSize, _ := root.Values["volume_size"].(float64)
		dataSize, _ := data.Values["size"].(float64)
		if total := rootSize + dataSize; total != 16 {
			t.Errorf("disks total %v GB, want the 16 GB from the cost estimate", total)
		}
	})
}

func TestDeployDocumentRunsTheTestedScript(t *testing.T) {
	check, deploy := encodedScript(t, "check-metadata.sh"), encodedScript(t, "deploy.sh")

	eachStack(t, environments, func(t *testing.T, name string, s stack) {
		var doc struct {
			Parameters map[string]struct{ AllowedPattern string }
			MainSteps  []struct {
				Inputs struct{ RunCommand []string }
			}
		}
		decode(t, document(t, s, "mini-lambda-"+name+"-deploy", "Command"), &doc)

		if len(doc.MainSteps) != 1 {
			t.Fatalf("document has %d steps, want 1", len(doc.MainSteps))
		}
		// Nothing may be deployed to a server that exposes its credentials.
		_, rest, found := strings.Cut(strings.Join(doc.MainSteps[0].Inputs.RunCommand, "\n"), check)
		if !found || !strings.Contains(rest, deploy) {
			t.Error("document does not contain the tested check-metadata.sh, then deploy.sh")
		}
		if got := slices.Sorted(maps.Keys(doc.Parameters)); !slices.Equal(got, []string{"Commit", "Digest"}) {
			t.Fatalf("parameters = %v, want Commit and Digest", got)
		}
		checkPattern(t, doc.Parameters["Commit"].AllowedPattern, strings.Repeat("a", 40))
		checkPattern(t, doc.Parameters["Digest"].AllowedPattern, "sha256:"+strings.Repeat("a", 64))
	})
}

// encodedScript returns a script as the document holds it: encoded, because SSM
// would read Docker's {{ }} as its own parameters.
func encodedScript(t *testing.T, name string) string {
	t.Helper()
	script, err := os.ReadFile("../../infra/modules/environment/" + name)
	if err != nil {
		t.Fatal(err)
	}
	return base64.StdEncoding.EncodeToString(script)
}

// checkPattern covers what stops the deploy role from running its own commands.
func checkPattern(t *testing.T, pattern, good string) {
	t.Helper()
	re, err := regexp.Compile(pattern)
	if err != nil {
		t.Fatal(err)
	}
	if !re.MatchString(good) {
		t.Errorf("pattern %q refuses %q", pattern, good)
	}
	for _, bad := range []string{"", "latest", good + "0", good[:len(good)-1], good + ";id", "$(id)" + good, good + "\nid"} {
		if re.MatchString(bad) {
			t.Errorf("pattern %q accepts %q", pattern, bad)
		}
	}
}

func TestTunnelReachesOnlyTheServicePort(t *testing.T) {
	var doc struct {
		SessionType string
		Properties  map[string]any
	}
	decode(t, document(t, load(t, "acc"), "mini-lambda-acc-tunnel", "Session"), &doc)

	if doc.SessionType != "Port" {
		t.Errorf("sessionType = %q, want Port", doc.SessionType)
	}
	if doc.Properties["portNumber"] != "8080" {
		t.Errorf("portNumber = %v, want the fixed port 8080", doc.Properties["portNumber"])
	}
	if host, ok := doc.Properties["host"]; ok {
		t.Errorf("tunnel can forward to another host: %v", host)
	}
}

func document(t *testing.T, s stack, name, typ string) string {
	t.Helper()
	for _, r := range s.ofType("aws_ssm_document") {
		if r.str("name") == name {
			r.want(t, map[string]any{"document_type": typ})
			return r.str("content")
		}
	}
	t.Fatalf("no SSM document named %s", name)
	return ""
}

func TestOnlyAccStopsAtNight(t *testing.T) {
	schedule := load(t, "acc").one(t, "aws_scheduler_schedule")
	schedule.want(t, map[string]any{
		"schedule_expression": "cron(0 23 * * ? *)", "schedule_expression_timezone": "UTC",
	})
	schedule.block("target").want(t, map[string]any{"arn": "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"})

	if found := load(t, "prod").ofType("aws_scheduler_schedule"); len(found) != 0 {
		t.Errorf("prod has a schedule: %s", found[0].Address)
	}
}

func TestSharedStorageIsPrivateAndCannotBeOverwritten(t *testing.T) {
	s := load(t, "shared")
	s.one(t, "aws_s3_bucket_public_access_block").want(t, map[string]any{
		"block_public_acls": true, "block_public_policy": true,
		"ignore_public_acls": true, "restrict_public_buckets": true,
	})
	s.one(t, "aws_s3_bucket_versioning").block("versioning_configuration").
		want(t, map[string]any{"status": "Enabled"})
	s.one(t, "aws_ecr_repository").want(t, map[string]any{"image_tag_mutability": "IMMUTABLE"})
}
